#!/usr/bin/env bash
# 宿主机每次重启后的 NPU 权限设置, 依据 docs/HOST-OPS.md 第 1 节。
# 仅覆盖"常规重启后 (每次必做)"; 新卡一次性操作 (ECC 等) 见 HOST-OPS.md 第 2 节。
# 非 root 运行时自动通过 sudo 重新执行自身。
set -uo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        printf '当前不是 root, 通过 sudo 重新执行...\n'
        exec sudo bash "$0" "$@"
    fi
    printf '需要 root 权限, 且系统中没有 sudo, 请以 root 执行本脚本\n' >&2
    exit 1
fi

fail_count=0

# ---- 1.1 NPU 设备节点权限 (必须) ----
printf '== 1.1 NPU 设备节点权限 ==\n'
dev_nodes=(/dev/davinci[0-9]* /dev/davinci_manager /dev/devmm_svm /dev/hisi_hdc) # 不能写 davinci?, ? 只匹配一位, 会漏掉 davinci10 及以上
found_dev=0
for dev in "${dev_nodes[@]}"; do
    [[ -e "${dev}" ]] || continue
    found_dev=1
    if chmod 666 "${dev}"; then
        printf '✅ chmod 666 %s\n' "${dev}"
    else
        printf '❌ chmod 666 %s 失败\n' "${dev}" >&2
        fail_count=$((fail_count + 1))
    fi
done
if [[ "${found_dev}" -eq 0 ]]; then
    printf '❌ 未找到任何 /dev/davinci* 设备节点, NPU 驱动可能没有加载\n' >&2
    fail_count=$((fail_count + 1))
fi

# ---- 1.2 PCIe BAR 窗口权限 (BAR MMIO 直访用, resource4 缺失仅警告) ----
printf '== 1.2 PCIe BAR 窗口权限 ==\n'
found_card=0
for pci_dev in /sys/bus/pci/devices/*; do
    [[ "$(cat "${pci_dev}/vendor" 2>/dev/null)" == "0x19e5" ]] || continue
    [[ "$(cat "${pci_dev}/device" 2>/dev/null)" == "0xd500" ]] || continue
    found_card=1
    bdf="${pci_dev##*/}"
    for res in resource4 resource4_wc; do
        if [[ ! -e "${pci_dev}/${res}" ]]; then
            printf '⚠️  %s 没有 %s, 跳过 (BAR MMIO 直访对该卡不可用)\n' "${bdf}" "${res}"
            continue
        fi
        if chmod 666 "${pci_dev}/${res}"; then
            printf '✅ chmod 666 %s/%s\n' "${bdf}" "${res}"
        else
            printf '❌ chmod 666 %s/%s 失败\n' "${bdf}" "${res}" >&2
            fail_count=$((fail_count + 1))
        fi
    done
done
if [[ "${found_card}" -eq 0 ]]; then
    printf '❌ lspci 层面未找到任何华为 d500 设备\n' >&2
    fail_count=$((fail_count + 1))
fi

# ---- 1.3 验证 ----
printf '== 1.3 验证 ==\n'
NPU_SMI="$(command -v npu-smi || true)"
# sudo 的 secure_path 不含 /usr/local/bin, root 下 command -v 可能找不到
[[ -n "${NPU_SMI}" ]] || NPU_SMI=/usr/local/bin/npu-smi
npu_smi() {
    if "${NPU_SMI}" "$@" 2>/dev/null; then
        return 0
    fi
    # 直接运行报 libc_sec.so 缺失时的回退 (见 HOST-OPS.md 通用说明)
    LD_LIBRARY_PATH=/usr/local/Ascend/driver/lib64/driver:/usr/local/Ascend/driver/lib64/common "${NPU_SMI}" "$@"
}

card_count=$(ls -d /sys/bus/pci/devices/* 2>/dev/null | while read -r d; do
    [[ "$(cat "${d}/vendor" 2>/dev/null)" == "0x19e5" && "$(cat "${d}/device" 2>/dev/null)" == "0xd500" ]] && echo "${d}"
done | wc -l)
chip_count=$(npu_smi info -m 2>/dev/null | grep -c '310P3' || true)
if [[ "${chip_count}" -eq $((card_count * 2)) && "${card_count}" -gt 0 ]]; then
    printf '✅ npu-smi 识别 %s 张卡 %s 颗芯, 与 PCIe 枚举一致\n' "${card_count}" "${chip_count}"
else
    printf '❌ PCIe 枚举到 %s 张卡 (应有 %s 颗芯), npu-smi 只识别 %s 颗芯\n' \
        "${card_count}" "$((card_count * 2))" "${chip_count}" >&2
    fail_count=$((fail_count + 1))
fi

for f in /dev/davinci[0-9]* /dev/davinci_manager /dev/devmm_svm /dev/hisi_hdc; do
    [[ -e "${f}" ]] || continue
    # devmm_svm 的驱动拒绝裸 open (与权限位无关, 实测 root 也被拒), 只验证权限位
    if [[ "${f}" == /dev/devmm_svm ]]; then
        if [[ "$(stat -c %a "${f}")" == "666" ]]; then
            printf '✅ %s 权限位 666 (驱动不接受裸 open, 跳过打开验证)\n' "${f}"
        else
            printf '❌ %s 权限位不是 666\n' "${f}" >&2
            fail_count=$((fail_count + 1))
        fi
        continue
    fi
    if ( : <> "${f}" ) 2>/dev/null; then
        printf '✅ %s 可读写打开\n' "${f}"
    else
        printf '❌ %s 读写打开失败\n' "${f}" >&2
        fail_count=$((fail_count + 1))
    fi
done
printf '提示: 容器内使用前, 建议在容器内再跑一遍上面的打开验证 (见 HOST-OPS.md 1.3)\n'

if [[ "${fail_count}" -gt 0 ]]; then
    printf '完成, 但有 %s 项失败\n' "${fail_count}" >&2
    exit 1
fi
printf '全部完成 ✅\n'
