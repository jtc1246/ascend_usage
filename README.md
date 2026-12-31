# Ascend C++ Usage

Atlas 300I Duo / Ascend 310P3 的纯 C++ 使用示例。包含 AscendCL 运行时、ACLNN MatMul 和 Ascend C 自定义 Kernel，不使用 Torch/TorchNPU。

## 示例

| 程序 | 内容 |
|---|---|
| `acl_memory_demo` | Device、Stream、Event、Device 内存和 H2D/D2D/D2H 拷贝 |
| `acl_gemm_demo` | ACLNN FP16 MatMul 两阶段接口与结果检查 |
| `ascendc_add_demo` | Ascend C FP16 向量加法，覆盖 Device 编译、Kernel 打包和 Host 启动 |

示例只用于验证编译、运行和数值正确性，不用于性能测试，也不是通用生产算子。

## 环境要求

- 已安装并能识别设备的昇腾驱动；
- CANN Toolkit 和与设备匹配的 ops 包；
- CMake 3.16 或更新版本；
- 支持 C++17 的 Host C++ 编译器；
- 当前验证环境：Atlas 300I Duo、两颗 310P3、CANN 9.0.0、x86_64、GCC 11.5。

默认 CANN 路径为 `/usr/local/Ascend/ascend-toolkit/latest`。自定义或隔离安装时，通过 `CANN_HOME` 指定包含 `set_env.sh` 的目录。

**如果机器目前只有驱动**，先阅读纯 C++ 用户态编译环境安装 ([docs/USER-SPACE-INSTALL.md](docs/USER-SPACE-INSTALL.md))。其中包含 CANN/310P ops 下载、SHA-256 校验、普通用户隔离安装、CMake venv 和环境检查脚本。

## 构建和运行

```bash
./build_demos.sh
./run_demos.sh
```

默认依次在 Device 0 和 Device 1 上运行。只验证一个 Device：

```bash
./run_demos.sh 0
```

使用非默认 CANN、CMake 或构建目录：

```bash
export CANN_HOME=/path/to/cann
export CMAKE_BIN=/path/to/cmake
export BUILD_DIR="$PWD/demos/build"
./build_demos.sh
./run_demos.sh
```

所有 Demo 都检查实际结果，成功时打印 `PASS`，失败时返回非零退出码。

## 文档

- 只有驱动时的用户态编译环境安装: [docs/USER-SPACE-INSTALL.md](docs/USER-SPACE-INSTALL.md)
- 宿主机运维清单: 重启/新卡接入的权限与 ECC 操作: [docs/HOST-OPS.md](docs/HOST-OPS.md) (每次重启后的权限设置可直接运行 [scripts/host_boot_setup.sh](scripts/host_boot_setup.sh))
- 详细使用说明、关键实现和注意事项: [docs/CPP-DEVELOPMENT-GUIDE.md](docs/CPP-DEVELOPMENT-GUIDE.md)
- 310P 性能特性与陷阱实测 (算力/带宽/延迟/mmad/ISA 静默坑/多卡): [docs/310P-PERFORMANCE.md](docs/310P-PERFORMANCE.md)
- 310P 卡上 CPU (AI CPU) 实测 (提交任意 C++ 任务/并行模型/28s 看门狗/通信延迟/访存带宽): [docs/310P-CPU-TEST.md](docs/310P-CPU-TEST.md), 测试代码在 [aicpu_tests/](aicpu_tests)
- AICPU 两个硬限制的排查记录 (28s 看门狗、跨芯内存, 为什么不行/试过哪些方案): [docs/310P-CPU-LIMITS.md](docs/310P-CPU-LIMITS.md)
- 最终双 Device 运行记录: [logs/run-final-both-devices.log](logs/run-final-both-devices.log)
- 第三方样例来源与许可说明: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## 实际项目

- [qwen3.8_27b_reference](https://github.com/jtc1246/qwen3.8_27b_reference)：基于本仓库环境与用法的完整实际项目，Qwen3.8-27B 在 310P 上的从零推理实现（W4A8、cube attention、双芯张量并行），实现说明见其 [qwen3.8_27b_reference/blob/main/docs/npu_impl.md](https://github.com/jtc1246/qwen3.8_27b_reference/blob/main/docs/npu_impl.md)。
- [glm5.3-mixed](https://github.com/jtc1246/glm5.3-mixed)：GLM-5.3 (753B MoE) 的 GPU + 4x Atlas 300I Duo (8 芯) 混合推理，路由专家 W4A8 八芯张量并行、1M 上下文。

## 缺卡后的手动恢复

当 `lspci -d 19e5:d500` 能看到卡、但驱动或 `npu-smi` 识别不全时，可运行：

```bash
sudo ./scripts/npu-recover.sh
```

脚本逐卡尝试直接 bind，失败后执行 bus reset 并重新 bind，等待芯片和 npu-smi 注册完成，最后输出恢复结果。健康且可见的卡不会被修改，可重复运行；不会设置开机自动执行。日志写入 `/var/log/npu-recover.log`。

只要卡在 npu-smi 中不可见，脚本就会执行恢复，不检查 `/dev/davinci*` 是否被进程占用；复位可能中断该卡上的现有任务，请确认可以接受业务中断后再运行。健康且 npu-smi 可见的卡不会被修改。

## 官方资源

- CANN 文档中心: [www.hiascend.com/document](https://www.hiascend.com/document)
- CANN Samples: [gitcode.com/cann/cann-samples](https://gitcode.com/cann/cann-samples)
- 归档 Ascend Samples: [gitee.com/ascend/samples](https://gitee.com/ascend/samples)
- 固件与驱动: [www.hiascend.com/hardware/firmware-drivers](https://www.hiascend.com/hardware/firmware-drivers)
