# 310P AICPU 两个硬限制: 任务时长与跨芯内存

记录 AICPU kernel 的两个重点限制及已验证的工程解法: **单任务 ~28 秒的看门狗**和**跨芯内存分配与保持**。本文保留失败方案, 也明确哪些方案在当前场景有实际价值。环境: Atlas 300I Duo, HDK 26.1.1, CANN 9.0.0, 2026-12-10。概览与可用结论见 [docs/310P-CPU-TEST.md](310P-CPU-TEST.md) 第 5、9 节, 实验代码在 [aicpu_tests/](../aicpu_tests) 03/04/05/12/13/17。

## 1. 常驻任务 ~28 秒上限

### 1.1 现象与归属

单个 AICPU 任务执行到 ~28 秒 (27~29, 含巡检粒度误差) 时被杀, 设备日志:

```
[ERROR] CCECPU(aicpu_custom_scheduler) [aicpusd_monitor.cpp:245][HandleTaskTimeout]
  Send timeout to tsdaemon, tsdaemon will kill aicpu-custom-sd process, op name[..._interface]
```

- 计时、判定、击杀**全部发生在卡上**: `aicpu_custom_scheduler` (用户 kernel 所在的 cust 调度进程) 的监控线程 (AicpuMonitor) 巡检任务时长, 超时后请求同在卡上的 tsdaemon 把**整个 cust 进程杀掉**。与宿主机驱动无关, 也不是硬件定时器, 就是设备 OS 里的一个用户态监控线程
- 该组件随**驱动/固件包**烧在卡上, 不随 CANN toolkit 走 — 换 CANN 版本大概率无效, 升级驱动/固件有可能改变行为
- 副作用 (对常驻设计反而有利): 看门狗不依赖 host 进程存活, host 崩掉残留的自旋任务 28 秒内必被清掉, 不会永久烧核

### 1.2 被杀的后果 (比"任务失败"严重得多)

1. 击杀是**进程级**的: 本 host 进程的所有流/上下文随之报废 (后续 launch 不执行、sync 全 507046 超时, 连 aclrtCreateStream 都可能阻塞)
2. cust 进程重启期间 (观察到 15 秒量级), **新提交的 AICPU 任务被静默丢弃**: 不报错、永不执行, 上层看就是任务凭空消失。禁止在看门狗击杀后立即重试
3. 连带陷阱: 任务自旋期间调 `aclrtResetDevice` 会挂死 (>90s 不返回); `aclrtStreamAbort`/`aclrtStreamStop`/`aclrtDeviceTaskAbort` 全部 207000 不支持 — **没有任何外部强停手段**, 唯一退出方式是任务自己轮询 GM 标志自愿 return (0.1~0.2ms)

### 1.3 尝试过且全部无效的方案 (aicpu_tests/03, 04)

| # | 方案 | 结果 |
|---|---|---|
| 1 | env `AICPU_MODEL_TIMEOUT=600` | 照死 ~28s。该 env 只控制 model 模式的 SetModelTimeoutFlag; 设备日志里 "Not set aicpu model timeout. Env is not set." 极具误导性, 它与任务级看门狗 (HandleTaskTimeout) 是两条路 |
| 2 | `aclrtSetOpExecuteTimeOut(WithMs)` / `aclrtSetOpWaitTimeout` | 调用返回成功, 照死。`aclrtGetOpExecuteTimeout` 查到默认值本来就是 547609ms >> 28s, 说明它管的不是这个看门狗 |
| 3 | launch 属性 `ACL_RT_LAUNCH_KERNEL_ATTR_TIMEOUT = 600` | 照死。为传该属性专门打通了手动下发链路 (`aclrtBinaryLoadFromData` cpuKernelMode=2 + `aclrtRegisterCpuFunc` + `aclrtLaunchKernelWithConfig`, 本身可用), 属性被接受但对 AICPU 监控无效 |
| 4 | 同上, TIMEOUT = 0 (指望"0=不限") | 照死 |
| 5 | `ACL_RT_LAUNCH_KERNEL_ATTR_TIMEOUT_US` 传极大值 | 照死 |
| 6 | kernel 内 `pthread_create` 挂 detached 常驻线程, 任务本体秒退 (看门狗只盯任务) | **seccomp EPERM**, cust 进程沙箱禁止建线程 (fork 同理) |
| 7 | 找编译期开关: `bisheng --help-hidden` 全部 aicpu 选项 | 没有任何 timeout 相关选项 |
| 8 | 逆向找阈值来源: host 侧 `libhost_aicpu_scheduler.so` 的 AicpuMonitor 系列函数 | 全是空桩 (host 部署形态), 真实逻辑在设备侧二进制里。后续已从驱动包的设备 rootfs 中提取到该二进制并找到硬编码阈值, 见 1.5 节 |

结论: 常规 CANN/ACL 用户接口下 ~28 秒不可配置; 但可通过 1.5 节的运行时定点 patch 解除当前进程的限制。

### 1.4 替代方案: 续租 (aicpu_tests/05)

不希望修改运行时代码时, 可让任务存活 20 秒自行 return, host 在 FAST_LAUNCH 流 sync 后立即重发下一代。实测 120 秒 6 代, **换代空窗 avg 0.55ms / max 0.66ms**; 服务协议走 GM 标志位, 空窗期命令留在 GM 不丢, 只多等零点几毫秒。注意: 租期要留足余量 (20s < 28s), 且绝不能让任务自然超时 (后果见 1.2)。需要长期常驻时优先用 1.5 节的运行时 patch, 续租作为替代。

### 1.5 驱动修改可行性与运行时 patch (aicpu_tests/15, HDK 26.1.1 实测)

驱动安装包确实包含完整的设备侧文件: `driver/device/filesystem-le.cpio.gz` 前 `0x2100` 字节是镜像头, 后面是 gzip + cpio rootfs; 其中有 `usr/lib64/libaicpu_custom_scheduler.so` 和 `var/aicpu_custom_scheduler`。宿主机 `.ko` 源码里只有镜像装载描述, 没有这套 AICPU 监控逻辑, 所以**只改宿主机内核模块无法实现**。

对 HDK 26.1.1 的设备库反汇编定位到:

- 虚拟地址/文件偏移 `0xab448`: `mov x20, #28`, 随后乘 tick 频率得到任务超时阈值 (另一分支为 60 秒), 这就是 28 秒的来源
- `0xca298`: `b.lo 0xca220`, 比较 [当前时间 - 任务开始时间] 与阈值, 未超时则跳回继续巡检; 超时的路径会调用 `SendKillMsgToTsd`

rootfs 镜像尾部有 `VCHS` 头及 CMS detached signedData (SHA256, RSA-PSS, 华为证书链), 没有有效私钥就无法生成新的有效签名。不过官方 `pkcs-enable` 定义为 `0=使能验签 / 1=禁用验签`, 本机查询结果为 **Disable**, 即当前已关闭签名校验。因此签名不是绝对阻止修改 rootfs 的条件; 修改后的镜像能否直接启动仍需单独刷写验证, 不能仅凭存在 CMS 块下结论, 也不建议在未准备恢复手段时尝试。

实际可用且不改镜像的做法是**运行时定点 patch**: 自定义 AICPU kernel 与监控线程同在一个 cust 进程, kernel 启动后用 `dlopen`/`dlsym`/`dladdr` 求该库基址, 核对导出符号偏移和原指令字, `mprotect` 临时放开对应文本页, 把 `0xca298` 的条件分支改为 `b 0xca220`, 再恢复 RX。这样只影响**当前 host 进程对应的 cust 调度进程**, 不写设备文件、不影响其它进程, 进程退出后自然消失。需要常驻时优先采用此方案, 续租作为替代。

下面是与 aicpu_tests/15 实测一致的完整核心函数, 在常驻 AICPU kernel 入口调用一次即可。仅适用于 HDK 26.1.1, 符号偏移或原指令不一致时拒绝修改:

```cpp
#include <cstdint>
#include <dlfcn.h>
#include <sys/mman.h>
#include <unistd.h>

static bool disable_aicpu_task_watchdog() {
    void* h = dlopen("libaicpu_custom_scheduler.so", RTLD_LAZY | RTLD_NOLOAD);
    if (!h) return false;
    void* sym = dlsym(h, "_ZN13AicpuSchedule22AicpuScheduleInterface18InitAICPUSchedulerEjiRKNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEEEjijb");
    Dl_info info{};
    if (!sym || dladdr(sym, &info) == 0) return false;
    if ((uint64_t)sym - (uint64_t)info.dli_fbase != 0xaa0d8) return false;
    volatile uint32_t* insn = (volatile uint32_t*)((uint8_t*)info.dli_fbase + 0xca298);
    if (*insn != 0x54fffc43) return false; // b.lo 0xca220
    uintptr_t page = (uintptr_t)insn & ~(uintptr_t)(getpagesize() - 1);
    if (mprotect((void*)page, getpagesize(), PROT_READ | PROT_WRITE | PROT_EXEC) != 0) return false;
    *insn = 0x17ffffe2; // b 0xca220: 超时也继续巡检, 仅当前 cust 进程生效
    __builtin___clear_cache((char*)insn, (char*)(insn + 1));
    mprotect((void*)page, getpagesize(), PROT_READ | PROT_EXEC);
    return true;
}
```

patch 前必须保留版本检查, 不要把偏移当成跨版本常量。任务仍须实现 GM 停止标志和主动退出; host 异常退出时的自动清理见下条。

安全约束与实测 (完整代码见 [aicpu_tests/15_watchdog_selfpatch](../aicpu_tests/15_watchdog_selfpatch)):

- 仅适用于上述精确版本; patch 前必须验证符号相对基址 `0xaa0d8`、原指令字 `0x54fffc43`, 不匹配则拒绝写
- `mprotect` 没被 cust seccomp 禁止 (与 `pthread_create` 的 EPERM 不同); patch 后执行 `__builtin___clear_cache`
- 原 `0x54fffc43` 改为 `0x17ffffe2` 后, 分别连续运行 45 秒和 **120 秒** (均远超 28 秒), 并通过 GM 标志正常退出; 原始输出见目录 `run.log` 和 `run_120.log`
- 该方式只是跳过任务超时击杀, **不是取消任务**: 正常运行仍应实现 GM 停止标志和主动退出。若更看重不修改运行时代码, 用 1.4 节续租即可
- **host 异常退出会自动清理, 不需要重启** (aicpu_tests/16): 任务 patch 后 host 用 `_Exit` 直接退出 (不写停止标志、不执行任何 ACL 清理), host 退出后第 4 秒 AICPU 占用仍为 14%, 第 10 秒已降为 0; 新进程随后提交任务成功。说明 host 进程退出导致设备句柄关闭后, 驱动/TS 会在数秒内清理对应 cust 进程和任务。应用层 GM 心跳仍可作为额外保险, 但不是避免永久烧核的唯一依赖

## 2. 跨芯内存分配与保持

### 2.1 背景

一张 Duo 卡两颗芯**共用一个设备 OS** (MemTotal = 两芯显存之和 94GB, 6 个 NUMA node: node0/1 = 两芯主池 ~42GB, node2/3 = 各 4GB p2p 预留, node4/5 = 各 432MB 系统区), GM 与 OS 内存同池 1:1 入账。物理上 CPU 访问对方芯内存的通路存在且可用, 但**直接解引用另一 device 的 GM 指针会挂死, 定向分配和长期保持也有严格限制**。

### 2.2 尝试过的方案与失败方式 (aicpu_tests/12, 13)

| # | 方案 | 结果 |
|---|---|---|
| 1 | 直接解引用另一个 device 的 GM 指针 (aclrtMalloc 的 VA) | **总线级挂死**: load 永不返回, 不是 SIGSEGV (handler 装好也没用, 对地址 16 这类普通野指针倒是能正常捕获), 28 秒后看门狗杀进程连坐。复现 3 次, 其中 1 次是缓冲误分配在另一 device 的 current context 上 — 多 device 程序给 AICPU 传指针前必须核对分配时的 context, 这个坑极隐蔽 |
| 2 | `set_mempolicy(MPOL_BIND)` 绑定 node 后 malloc | seccomp 拦截, 返回 -1 (`get_mempolicy` 同样被拦, 连查询页面落点都不行, 只能靠 node MemFree 差值推断) |
| 3 | "占满本地 → malloc 溢到对面 → 释放本地占位"钉住远端页 | **钉不住**: 占满时分配确实落到远端 node (可用, 远端读 4.1 / 写 5.1 GB/s, 本地 6.7 / 23.6), 但 `numa_balancing=1` 且无法关闭 (文件系统只读), 本地腾出空间后内核把页自动迁回本地, 几轮触碰后全部回流 |
| 3b | 上述过程**不释放本地占位** (aicpu_tests/17) | **可以稳定使用**: 本芯 GM 保持占满期间, 远端初始/最终页数完全一致 (N0=278 N1=524011, 2GB 多轮读写不回迁)。代价是使用周期内必须持续占着本芯 GM, 用完先 `munmap` 远端再释放占位 |
| 3c | `mbind` / `move_pages` / `set_mempolicy_home_node` 定向到 node1 | 全部 -1 EPERM (seccomp), `/proc/self/numa_maps` 验证落点未变 |
| 3d | `mlock` / `mlock2` 防回迁 | 全部 EPERM; `MAP_LOCKED` 虽能建映射但 `smaps Locked=0`, 释放占位后仍回迁; `prlimit64` 提额同样 EPERM; `sched_setaffinity` 切到另一芯 CPU 也 EPERM |
| 4 | 两芯的 AICPU 任务共享一块内存 (做纯卡内跨芯桥) | 全堵死: 两芯任务跑在**两个独立的 cust 进程** (pid 不同) → malloc 不共享; `shm_open` 失败; `/dev/shm` `/tmp` `/var/tmp` `/run` `/home` 全只读, 建不了任何文件 → 文件 mmap MAP_SHARED 不可行; SysV `shmget` 失败。沙箱只留了"算 + 读系统文件 + 读写本 device GM/堆/栈" |

### 2.3 结论与替代

- **被动借用是正常功能**: 本芯内存紧张时 malloc 自动落到对面芯 (带宽打 6~8 折), 宽松后自动迁回, 全程无感 — 对"AICPU 自己的工作内存"这个用途反而省心
- **需要稳定使用另一芯内存时用"保持本芯占满"方案** (aicpu_tests/17): host 先用 aclrtMalloc 吃满本芯 GM, AICPU 普通匿名 `mmap` 自然溢到 node1, 整个使用周期不释放占位, 最后先 `munmap` 远端再释放占位。对照日志: 释放后只剩 65536 页在 node1, 保持则初始/最终 N0/N1 完全不变。它不依赖 `mbind`/`mlock`/CPU 亲和性, 适合长期大缓冲; 缺点是会长期占着本芯 GM
- **当前主场景不需要卡内跨芯通信**: 主要需求是 host 向多张 300I Duo 广播并收集结果, 同一张卡两个芯之间直接通信的收益有限。上述保持方案仅用于确需长期驻留另一芯大缓冲的场景, 不建议仅为卡内通信专门设计数据通路
- **主动指定远端节点 / 两颗芯共享**: 上述 NUMA 定向接口均被 seccomp 禁止, 没有零成本方案, 别设计依赖它们的方案
- 跨芯同步的实用通道是 **host 用 BAR MMIO 当中继** (core0 ↔ host ↔ core1 端到端往返 4.1µs, aicpu_tests/13 的 demo2), 跨芯数据仍走 DMA 经 host 中转; AICPU 在跨芯链路上帮不上忙

## 3. AICPU 不能下发 kernel (附: 等效方案已验证)

**限制**: AICPU 任务无法向 AI Core (或 AICPU 自己) 提交新任务。

- 下发链路 (`aclrtBinaryLoadFromData` / `rtsLaunchCpuKernel` / 写 SQ 提交队列) 全部在 host 侧 runtime 里, 设备侧没有对应用户接口; 任务只能由 host 提交进 stream、由卡上 TS 派发, AICPU 只是被派发的引擎之一
- 沙箱现状让它更没悬念: cust 进程连建线程/建文件/shm/mempolicy 都被 seccomp 禁了 (见第 1、2 节), 不存在暴露任务队列的可能
- HCCL/MC2 在 910 系列上的"设备侧 AICPU 驱动任务"是华为固件特权代码的内部用法 (toolkit 里的 aicpu_hccl/aicpu_mc2 可证), 不对用户开放
- **底层 HAL 复核 (HDK 26.1.1)**: `halSqTaskSend` 在设备库里就是 `NOT_SUPPORT` 桩 (`0xfd554: mov w0, #65534; ret`); host 实际走的 `halSqMemGet + halSqMsgSend` 路径在 cust 里能解析并进入, 但对 host 已存在的 stream SQ 返回 `cmdPtr=null` (SQ 内存未映射到 cust 进程), `TSDRV_FLAG_REUSE_SQ` 也失败于 `TsDrvGetSqDbMmap`。cust 持有的 fd 是 `/dev/npu_device_cust`, 不能替代普通 devdrv fd 完成 SQ 门铃映射; 再开 `devdrv_device0` 又是 EAGAIN。结论仍是不能从 AICPU 向 host 已建 stream 直接提交 AI Core 任务
- **即使未来通过自定义普通进程实现卡内提交, 也不应把它当作延迟优化手段**: 卡内 GM doorbell 往返已有 **1.4~1.8µs**, 与 host 经 BAR MMIO 通知处于同一量级, 主要成本是缓存一致性传播和轮询, 不是 PCIe。卡内提交的价值只能是 host 解耦和独立运行, 而不是明显降低延迟
- 注意测试判据: **空 target stream 的 sync 成功不能证明 NOP 已提交**, 必须同时检查发送函数确实执行、SQ slot 非空以及目标 stream 的完成状态; 本调查早期就出现过 `dlsym` 失败提前返回、空流 sync 造成的假阳性
- 未尝试的邪路: kernel 里 open /dev 下的驱动节点直接打 ioctl — 无文档、跨驱动版本必碎, 不建议投入

**等效方案 (已验证, 见 [310P-CPU-TEST.md](310P-CPU-TEST.md) 7.1 节)**: host 预下发带 GM 门的 kernel, AICPU 写标志放行, 往返 1.4~1.8µs; 参数/分支选择通过 GM 任务描述符动态化。实测边界: 设备侧单流可排队 ~750+ 个预下发 kernel, host 异步补货 2.4µs/个; AI Core 自旋门不受 28s 看门狗管 (走 547s 算子超时), 比 AICPU 侧宽松得多。
