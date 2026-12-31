#!/usr/bin/env bash
# Manually recover Atlas 300I Duo cards that PCI enumerated but the driver missed.
# Safe to rerun. Healthy, visible cards are left alone.
set -u -o pipefail

DRIVER_DIR=/sys/bus/pci/drivers/devdrv_device_driver
LOG_FILE=/var/log/npu-recover.log
READY_WAIT_SECONDS=180
NPUSMI_TIMEOUT=45
NPUSMI_BIN=${NPUSMI_BIN:-/usr/local/bin/npu-smi}

if [[ ${EUID} -ne 0 ]]; then
    echo "请用 root 运行：sudo $0" >&2
    exit 1
fi
if [[ ! -d "$DRIVER_DIR" ]]; then
    echo "驱动目录不存在：$DRIVER_DIR（drv_pcie_host 是否已加载？）" >&2
    exit 1
fi

exec > >(tee -a "$LOG_FILE") 2>&1
log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }

is_bound() { [[ -e "$DRIVER_DIR/$1" ]]; }
all_bdfs() { lspci -D -d 19e5:d500 | awk '{print $1}' | sort; }
bound_bdfs() { find "$DRIVER_DIR" -maxdepth 1 -name '0000:*' -printf '%f\n' | sort; }
chip_nodes() { find /dev -maxdepth 1 -regextype posix-extended -regex '/dev/davinci[0-9]+' | wc -l; }

bind_card() {
    local bdf=$1
    log "$bdf: bind"
    if echo "$bdf" > "$DRIVER_DIR/bind" 2>/dev/null; then
        log "$bdf: bind 成功"
        return 0
    fi
    log "$bdf: bind 失败"
    return 1
}

reset_card() {
    local bdf=$1 wait_s=${2:-15}
    log "$bdf: bus reset，等待 ${wait_s}s"
    if ! echo 1 > "/sys/bus/pci/devices/$bdf/reset" 2>/dev/null; then
        log "$bdf: bus reset 失败"
        return 1
    fi
    sleep "$wait_s"
}

recover_unbound_card() {
    local bdf=$1
    log "$bdf: 未绑定，开始恢复"
    # A merely slow BIOS may have become ready since boot; avoid a reset if possible.
    if bind_card "$bdf"; then
        return 0
    fi
    if reset_card "$bdf" 15 && bind_card "$bdf"; then
        return 0
    fi
    log "$bdf: 第一次 reset+bind 仍失败，延长 BIOS 启动等待后再试"
    if reset_card "$bdf" 45 && bind_card "$bdf"; then
        return 0
    fi
    log "$bdf: 本轮恢复失败；运行中崩死的卡可能需要整机断电后才能恢复"
    return 1
}

wait_for_bound_chips() {
    local expected=$(( $(bound_bdfs | wc -l) * 2 ))
    local start=$SECONDS actual
    if (( expected == 0 )); then
        return 0
    fi
    log "等待已绑定卡的设备 OS 上线：目标 $expected 颗芯片，最多 ${READY_WAIT_SECONDS}s"
    while true; do
        actual=$(chip_nodes)
        if (( actual >= expected )); then
            log "设备节点已就绪：$actual/$expected"
            return 0
        fi
        if (( SECONDS - start >= READY_WAIT_SECONDS )); then
            log "等待节点超时：$actual/$expected（继续检查 npu-smi 状态）"
            return 1
        fi
        sleep 5
    done
}

npu_smi_snapshot() {
    # Do not let a driver-side wait block the recovery script itself.
    NPUSMI_OUTPUT=$(timeout "$NPUSMI_TIMEOUT" "$NPUSMI_BIN" info 2>&1)
    NPUSMI_RC=$?
    return "$NPUSMI_RC"
}

visible_bdfs() {
    printf '%s\n' "$NPUSMI_OUTPUT" | grep -oE '0000:[0-9A-Fa-f]{2}:00\.0' | tr 'A-F' 'a-f' | sort -u
}

wait_for_npu_smi_card() {
    local bdf=$1 max_wait=${2:-120} start=$SECONDS
    log "$bdf: 等待 npu-smi 注册，最多 ${max_wait}s"
    while true; do
        if npu_smi_snapshot && visible_bdfs | grep -Fxq "$bdf"; then
            log "$bdf: npu-smi 已可见"
            return 0
        fi
        if (( SECONDS - start >= max_wait )); then
            log "$bdf: 等待 npu-smi 可见超时"
            return 1
        fi
        sleep 5
    done
}

any_davinci_open() {
    local fd target
    for fd in /proc/[0-9]*/fd/*; do
        target=$(readlink "$fd" 2>/dev/null) || continue
        [[ $target == /dev/davinci* ]] && return 0
    done
    return 1
}

log "===== 开始 NPU 恢复 ====="
mapfile -t expected < <(all_bdfs)
if (( ${#expected[@]} == 0 )); then
    log "lspci 未发现 19e5:d500 设备，无卡可恢复"
    exit 1
fi
log "PCIe 共检测到 ${#expected[@]} 张卡：${expected[*]}"

failed=0
for bdf in "${expected[@]}"; do
    if is_bound "$bdf"; then
        log "$bdf: 已绑定，跳过"
    else
        recover_unbound_card "$bdf" || failed=1
    fi
done
wait_for_bound_chips || true

# A card can be driver-bound but absent from npu-smi if devmng loaded too late.
# Repair that state only after a valid npu-smi response, and never with open NPU fds.
if npu_smi_snapshot; then
    mapfile -t visible < <(visible_bdfs)
    for bdf in $(bound_bdfs); do
        if ! printf '%s\n' "${visible[@]}" | grep -Fxq "$bdf"; then
            # Device nodes appear before devmng finishes registration. Give that
            # registration a chance to complete instead of resetting a second time.
            if wait_for_npu_smi_card "$bdf" 60; then
                continue
            fi
            if any_davinci_open; then
                log "检测到有进程正在使用 /dev/davinci*，跳过重绑 $bdf，避免影响业务"
                failed=1
                continue
            fi
            log "$bdf: 已绑定但 npu-smi 不可见，执行 unbind → reset → bind"
            if ! echo "$bdf" > "$DRIVER_DIR/unbind" 2>/dev/null; then
                log "$bdf: unbind 失败"
                failed=1
                continue
            fi
            sleep 3
            if reset_card "$bdf" 15 && bind_card "$bdf"; then
                wait_for_bound_chips || true
                wait_for_npu_smi_card "$bdf" 120 || failed=1
            else
                failed=1
            fi
        fi
    done
else
    log "npu-smi 当前异常或超时（rc=$NPUSMI_RC），不盲目重绑已绑定卡"
    failed=1
fi

log "===== 最终检查 ====="
final_rc=0
if npu_smi_snapshot; then
    mapfile -t visible < <(visible_bdfs)
    missing=()
    for bdf in "${expected[@]}"; do
        if ! printf '%s\n' "${visible[@]}" | grep -Fxq "$bdf"; then
            missing+=("$bdf")
        fi
    done
    printf '%s\n' "$NPUSMI_OUTPUT"
    if (( ${#missing[@]} == 0 )); then
        log "恢复完成：${#expected[@]} 张卡全部在 npu-smi 中可见"
    else
        log "仍有 ${#missing[@]} 张卡未恢复：${missing[*]}"
        final_rc=2
    fi
else
    log "卡侧恢复动作已执行，但 npu-smi 仍异常/超时（rc=$NPUSMI_RC）"
    final_rc=3
fi
if (( failed != 0 && final_rc == 0 )); then
    final_rc=1
fi
log "===== 本轮结束，退出码 $final_rc；日志：$LOG_FILE ====="
exit "$final_rc"
