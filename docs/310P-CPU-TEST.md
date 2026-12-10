# 310P 卡上 CPU (AI CPU) 实测 (Atlas 300I Duo)

对 310P3 片上 CPU 的可用性与性能实测: 如何给它提交任意 C++ 代码、并行模型、看门狗限制、与 AI Core / host 的通信延迟、访存带宽。测试环境: Atlas 300I Duo, 驱动 HDK 26.1.1, CANN 9.0.0, 2026-12-10。测试代码全部在 [aicpu_tests/](../aicpu_tests) (01~08, 各自独立工程, 结果日志随目录提交)。

核心结论: **310P 可以用新版 Ascend C 的 `<<<>>>` 语法直接给 AI CPU 提交任意 C++ 任务** (官方样例支持列表只写了 A2/A3/950, 实测 310P 全链路可用); 每芯 7 个并行 worker; 最大限制是 **~28 秒的任务级看门狗** (设备侧写死, 所有已知配置手段均无效), 常驻服务用"续租"模式解决 (实测换代空窗 ~0.55ms)。

## 1. 硬件与配置

- 每颗 310P3 集成 8 个自研 TaiShan V200M 核 (ARM64, 1.9GHz), 按功能划分为 AI CPU 和 Ctrl CPU。本卡实测 `npu-smi info -t cpu-num-cfg -i <id> -c 0` = **AI CPU 7 : Ctrl CPU 1 : data 0**; `-t usages` 可看 `Aicpu/Ctrlcpu Usage Rate`; `-t aicpu-config` 本卡不支持
- Ctrl CPU 跑设备侧 OS (显存里 ~2GB 固件预留 + ~1.4GB 常驻就是它的, 见 [310P-PERFORMANCE.md](310P-PERFORMANCE.md) 第 2 节); AI CPU 跑任务。设备 OS 的 `sysconf(_SC_NPROCESSORS_ONLN)` 返回 16, 芯 0 的任务绑在 cpu1-7, 芯 1 的显示为 cpu9-15 (编号含义未深究, 不影响使用)
- 官方定位 (CANN 9.2 文档): AI CPU 是 device 侧 ARM64 处理器, **与 AI Core 相同的内存访问能力 (直接读写 GM)**, 运行环境是基础 Linux, 可用 libc / C++ 标准库 / STL

## 2. 编程与构建

CANN 9.0 的新 ASC 框架 (非传统 CpuKernel 自定义算子包那条路), 用法 (完整工程见 aicpu_tests 任一目录, 结构参考 cann-samples 的 `Samples/0_Introduction/04_aicpu`):

- CMake: `find_package(ASC REQUIRED)` + `find_package(AICPU REQUIRED)` + `project(x LANGUAGES ASC AICPU CXX)`, 编译选项 `--npu-arch=dav-2002` (310P) 和 `--cce-aicpu-launch-with-interface`
- kernel 写在 `.aicpu` 文件: `__global__ __aicpu__ uint32_t my_kernel(Args args)`, Args 是按值传入的 struct, 其中的 device 指针 (aclrtMalloc 的 GM 地址) 在 kernel 里直接解引用
- host 写在 `.asc` 文件 (bisheng 编译): `extern __global__ __aicpu__ uint32_t my_kernel(Args);` 然后 `my_kernel<<<N, 0, stream>>>(args)`, 与 AI Core 任务同样入流、同样 sync/event
- 需要新布局的 CANN 安装 (顶层有 `asc/`、`compiler/`、`set_env.sh`); 老的 ascend-toolkit 布局没有这套 cmake 模块
- 编译目标 cortex-a55 (armv8.2 + neon + crypto + dotprod + fullfp16), sysroot 是 gcc 7.3 的 libstdc++ (`-std=c++17`, `_GLIBCXX_USE_CXX11_ABI=0`), 实际跑在 TaiShan 核上
- `<<<>>>` 底层 = `aclrtBinaryLoadFromData` (cpuKernelMode=2, 载荷是嵌在可执行文件 `.aicpu_binary` 段里的一个普通 aarch64 so) + `aclrtRegisterCpuFunc` (函数名 = 修饰名 + `_interface`) + `aclrtLaunchKernelWithConfig`。手动走这三步也验证可用 (aicpu_tests/03 的 manual 模式), 可以自己传 launch 属性

## 3. 能跑什么: 任意纯计算 C++ (aicpu_tests/01)

实测全部正确: 复杂分支循环 (collatz)、`std::vector` 百万级 push_back + `std::sort`、`std::unordered_map` 20 万条、`new` 64MB + 读写校验、深递归、`clock_gettime`、`sched_getcpu`、`sin/cos` (结果与 host **逐位一致**)。`AscendC::printf` 经 runtime 回传到 host stdout。

时钟 (aicpu_tests/09): `clock_gettime` (MONOTONIC/REALTIME) 和 `gettimeofday` 都可用且走 vDSO, **~36.5 ns/次 ≈ 27.5M 次/秒** (host x86 对照 21.4 ns); **`cntvct_el0` EL0 可直读**, `mrs` 一条指令 **1.05 ns/次** (~950M 次/秒), `cntfrq_el0` = 38.4MHz 即分辨率 26 ns — 自旋循环里限频/计时用 cntvct 直读, 比 clock_gettime 便宜 35 倍, 26ns 分辨率对这类用途足够。

限制:

- 文件读可用 (/proc、/sys 的 fopen/fgets 正常, 内存测试和 NUMA 测试都靠它); `sigaction` + `siglongjmp` 可用 (SIGSEGV 可捕获恢复)
- **不能自建线程**: kernel 里 `pthread_create` 被 seccomp 拒绝 (EPERM, aicpu_tests/04), fork 同理不用想; `set_mempolicy`/`get_mempolicy` 同样被拦; shm_open、SysV shmget、创建任何文件 (/dev/shm /tmp 等全只读) 也全部不行 — 沙箱只留了"算 + 读系统文件 + 读写 GM/堆/栈"
- 没有 blockIdx 之类的 API (`aicpu_api.h` 只有 printf / assert / DataStoreBarrier), 多实例用 GM 原子自增自行分工
- malloc 的内存与 GM 同池 (见第 9 节), 余量 = 总池减去两芯已分配的 GM; 与 host 交换的大数据仍走入参 GM 指针

## 4. 执行模型与并行 (aicpu_tests/02)

- `<<<N>>>` = **N 个并行实例** (同一函数调 N 次, 自动散到各核), 不是占位参数
- **单芯并发额度 = 7** (worker 绑核 1-7, 核 0 留给 Ctrl): N≤7 完美并行 (实测每实例耗时与单跑完全一致, 零干扰); N>7 干净排队, wall 按 ceil(N/7) 整倍增长, **排队不拖慢在跑的实例**
- 双芯各自满载互不干扰 (同时 `<<<7>>>`, 单实例耗时差 +0.4%)
- 用户 kernel 跑在独立的 `aicpu_custom_scheduler` 进程 (与内置 AICPU 算子的主调度进程隔离), 看门狗杀的也是这个进程 (见下)
- 纯标量吞吐校准: xorshift64 依赖链 6 周期/轮, 符合 1.9GHz 标量核预期

任务提交开销 (空 kernel 只做一次原子计数, FAST_LAUNCH|FAST_SYNC 流, aicpu_tests/10):

| 提交模式 | 平均/任务 | 吞吐 |
|---|---|---|
| 单流, 提交一个阻塞等一个 | **43.2 µs** | 23k 任务/秒 |
| 单线程 7 流滑动窗口 (在飞≤7) | 14.7 µs | 68k 任务/秒 |
| 7 线程各自"提交+阻塞等" (在飞=7) | 15.1 µs | 66k 任务/秒 |
| 单线程单流异步狂发 (设备计数器限池, cap=1000/100 无差别) | 20.1 µs | 50k 任务/秒 |
| 7 线程 7 流异步狂发 (cap=1000/线程) | **7.3 µs** | **137k 任务/秒** |

- [launch+等完成] 往返 43µs, 比 AI Core kernel 的 26µs ([310P-PERFORMANCE.md](310P-PERFORMANCE.md) 第 5 节) 贵 ~17µs (要经 cust 进程的 worker 线程执行)
- host 侧纯 launch 调用本身只要 **2.4 µs** (队列不满时); 单流异步的 20µs/任务是设备侧单流派发的串行瓶颈, launch 调用在队列顶满后会阻塞成同速 (cap=1000 时实测 launch 调用变 20µs/次, 就是被内部队列深度顶住)
- 多流可以摊薄设备侧派发: 7 流窗口 15µs, 7 流深队列 7.3µs — 要吞吐就多流 + 异步, 要延迟就预下发常驻任务走 GM 标志位 (1.7µs 往返, 见第 7 节), 别用任务提交当高频通道

## 5. ~28 秒任务看门狗 (核心限制, aicpu_tests/03)

单个 AICPU 任务执行 **~28 秒**后, 设备侧 `aicpu_custom_scheduler` 的监控线程 (`aicpusd_monitor.cpp HandleTaskTimeout`) 会请求 tsdaemon **把整个 cust 调度进程杀掉**。计时、判定、击杀全部发生在卡上, 与宿主机无关。

以下常规接口绕法全部无效 (完整排查记录见 [310P-CPU-LIMITS.md](310P-CPU-LIMITS.md)):

| 手段 | 结果 |
|---|---|
| env `AICPU_MODEL_TIMEOUT=600` | 照杀 (该 env 只管 model 模式的另一个标志) |
| launch 属性 `ACL_RT_LAUNCH_KERNEL_ATTR_TIMEOUT` = 600 / 0 | 照杀 |
| launch 属性 `ACL_RT_LAUNCH_KERNEL_ATTR_TIMEOUT_US` 极大值 | 照杀 |
| `aclrtSetOpExecuteTimeOut(WithMs)` / `aclrtSetOpWaitTimeout` | 照杀 (查询默认值 547s, 管的是另一条链路) |
| kernel 里 pthread_create 把活挂到常驻线程 | seccomp EPERM |

被杀的后果很严重 (必须在设计上避免触发):

- 本 host 进程的流/上下文全坏 (后续 launch 不执行、sync 全超时, 连 aclrtCreateStream 都可能阻塞)
- cust 进程重启期间 (观察到 15 秒量级), **新提交的 AICPU 任务被静默丢弃**: 不报错、永不执行, 对上层表现为任务"消失"
- 副作用也有好处: 不依赖宿主机进程存活, host 崩了残留的自旋任务 28 秒内一定被清掉, 不会永久烧核

**首选方案 = 当前进程运行时 patch (aicpu_tests/15, HDK 26.1.1 限定)**: 驱动包内的设备 rootfs 可提取, 已定位设备库的 `mov x20, #28` 和超时比较分支; rootfs 有 CMS 签名但当前 `pkcs-enable=Disable` (验签关闭), AICPU kernel 可在同一 cust 进程内用 `mprotect` 对该比较分支做版本校验后的定点 patch。实测 45 秒和 120 秒存活并正常退出, 示例代码见 [310P-CPU-LIMITS.md](310P-CPU-LIMITS.md) 1.5 节。仍必须保留 GM 主动退出协议。

**替代方案 = 续租 (aicpu_tests/05)**: 任务存活 20 秒自行 return, host 在 FAST_LAUNCH 流上 sync 后立即重发下一代。实测 120 秒 6 代, **换代空窗 avg 0.55ms / max 0.66ms**; 服务协议走 GM 标志位, 空窗期间命令留在 GM 里不丢, 只是响应多等零点几毫秒。适合不希望修改运行时代码的场景。

## 6. 停止语义 (aicpu_tests/03 abort 模式)

- **主动停止单个运行中任务, 唯一可靠方式 = GM 标志位自愿退出**: host 同步 memcpy 写标志 → 任务轮询到后 return, 实测从写标志到 sync 返回 **0.08~0.2 ms**; host 进程异常退出则另有驱动/TS 的自动清理路径 (见 [310P-CPU-LIMITS.md](310P-CPU-LIMITS.md) 1.5 节)
- 外部强停 API 在 310P 全军覆没: `aclrtStreamAbort` / `aclrtStreamStop` / `aclrtDeviceTaskAbort` 全部返回 207000 (不支持); **任务还在自旋时调 `aclrtResetDevice` 会挂死** (>90 秒不返回, 别这么做)
- 任务在跑时本进程其它流一切正常 (abort 失败后新建流、新任务都正常执行)

## 7. 通信与延迟 (aicpu_tests/06, 07)

GM 标志位 ping-pong 实测 (双方都是裸 load/store 轮询):

| 路径 | 平均往返 | 最小 |
|---|---|---|
| AICPU ↔ AI Core kernel | **1.4~1.8 µs** | 1.15 µs |
| host (4B 同步 memcpy) ↔ AICPU | 12.3 µs | 10.9 µs |
| host (BAR MMIO 直访) ↔ AICPU | **1.71 µs** | 1.16 µs |

- **cache 一致性: AICPU 侧裸 volatile 读写即可**, 不需要任何 dc civac/cvac (与 host DMA 写、host BAR 写、AI Core dcci 写三个方向都实测双向一致; 加 civac 结果相同、速度相近)。AI Core 侧照旧必须 volatile + 每次 dcci ([310P-PERFORMANCE.md](310P-PERFORMANCE.md) 第 8 节第 11 条)
- AICPU 写数据后、写标志前用 `AscendC::DataStoreBarrier()` (就是 `dsb st`) 保序
- 含义: AICPU 可以当卡内 doorbell 主控, 以与 host BAR 直访同级的延迟 (~1.2µs) 放行预下发的自旋 AI Core kernel, 也可以通过 BAR 标志页与 host 做双向零 API 通信 (标志页探测复用 qwen3.8_27b_reference 的 qwen_npu/bar.h, 已拷贝到 aicpu_tests/07)
- host↔AICPU 的 memcpy 路 12.3µs 与之前 host↔AI Core 的 memcpy doorbell (12.2µs) 一致, 瓶颈在 memcpy 链路不在对端

### 7.1 AICPU 当调度员: 预下发 + 门控 (代替"从 AICPU 下发 kernel")

AICPU **不能**向 AI Core 提交任务 (下发链路全在 host runtime, 设备侧无接口, 详见 [310P-CPU-LIMITS.md](310P-CPU-LIMITS.md) 第 3 节), 但预下发 + 门控可以凑出等效语义。

**不要仅为了降低延迟而追求"从 NPU CPU 直接提交 kernel"**: 卡内 GM doorbell 往返本身就要 **1.4~1.8µs**, 与 host 经 BAR MMIO 提交/通知处于同一量级, 主要成本在缓存一致性传播和轮询, 不在 PCIe。即使未来通过自定义普通进程实现卡内提交, 它的价值也主要是 host 解耦和独立运行, 而不是明显的延迟优化。

- host 预下发带 GM 门 (db_gate 式自旋) 的 AI Core kernel, AICPU 写 GM 标志放行, **放行往返 1.4~1.8µs** (与 host 走 BAR 同级)
- 动态参数: AICPU 放行前把任务描述符 (分支选择/shape/地址) 写进 GM, kernel 过门后先读描述符再干活; "动态选 kernel" = 预下发通用 worker 按描述符分支, 或多条带门的链由 AICPU 决定放行哪条 (未放行的用"跳过"标志统一收掉)
- 边界条件 (均已实测): 预下发是消耗品, 每个 kernel 放行一次即结束, host 持续补货 (异步 launch 2.4µs/个, 设备侧单流可排队 ~750+); **AI Core 自旋门不受 28 秒看门狗管** (那是 AICPU cust 进程专属, AI Core 走 547s 算子超时), 门可以开很久; AICPU 调度员本体常驻优先用运行时 patch (第 5 节), 续租作为替代
- 组合形态: host 批量预下发带门的 kernel 链 → 常驻 AICPU 调度员 (放行 / 读结果 / 写描述符) → host 只补货和收发请求

## 8. AICPU 访显存带宽 (aicpu_tests/08)

1GB 缓冲, 2 遍:

| 模式 | 单任务 | 7 任务并行合计 |
|---|---|---|
| 朴素 u64 读 | 7.3 GB/s | 29.4 GB/s |
| NEON + 预取读 (128B/轮) | 8.9 GB/s | 28.3 GB/s |
| NEON 流式写 | 28.5 GB/s | 27.3 GB/s |

- **CPU 簇到 DRAM 的口径封顶 ~29 GB/s** (vs AI Core/DMA 的 204 GB/s): 读单核受延迟限制 (优化只 +22%), 写单核即可打满口径
- 含义: AICPU 适合逻辑复杂、数据量小的活; 按字节算力比它碰大数据不如 AI Core 一个数量级

## 9. AICPU 侧内存 (aicpu_tests/11)

- **一张 Duo 卡两颗芯共用一个设备 OS**: 设备侧 /proc/meminfo 的 MemTotal = 94018 MB, 正好等于两颗芯可见显存之和 (47301 + 46717, 关 ECC 值) — "两个独立 device" 只是 ACL 层的呈现, CPU/OS 层是一体的 (这也解释了第 1 节的 nproc=16 和两芯 worker 的 cpu 编号 1-7 / 9-15)
- **GM 与 OS 内存是同一个池子, 入账 1:1**: aclrtMalloc 吃满芯 0 的 44.5GB 后, 设备 OS 的 MemAvailable 从 91.6GB 掉到 45.8GB; kernel 里 malloc 256MB 并触碰后, 进程 RSS +256MB、MemAvailable −256MB, free (munmap) 后全数归还 — 无隐藏放大
- **GM 占满不影响 AICPU 任务**: 芯 0 的 GM 只剩 ~200MB 时, 纯栈任务、1K/10K/100K/1M 小块 malloc、256MB 大块 malloc 全部正常 (余量来自另一颗芯的份额 + OS 预留; 推论: 两芯 GM 都吃满时 AICPU malloc 的余量只剩 ~2GB 量级)
- **有完整虚拟内存, overcommit_memory=1 (always)**: malloc 64GB (远超可用) 照样成功 (~20-30µs, 只建 VA 映射); ⚠️ malloc 成功不代表内存存在, 真写超了会 OOM 杀进程 (后果等同看门狗击杀, 见第 5 节)
- malloc 速度 (glibc 稳态, 释放的块被缓存复用):

| 大小 | 纯 malloc+free | malloc+逐页触碰+free |
|---|---|---|
| 1K | 22 ns | 24 ns |
| 10K | 67 ns | 71 ns |
| 100K | 68 ns | 150 ns |
| 1M | 70 ns | 2.0 µs |
| 16M | 92 ns | 155 µs |

- **缺页 (首次触碰) ≈ 1.9 µs/页** (4KB, 含零填; 同页二次写只要 36ns, 无 THP 迹象) — 折合 **~0.5 ms/MB**: 新大缓冲第一次用很贵, 常驻服务的缓冲应启动时触碰预热
- 并发分配: 7 实例同时 malloc(1M)+触碰+free, 单次 2.0 → 5.8 µs, 有竞争但可用

### 9.1 NUMA 拓扑与跨芯内存 (aicpu_tests/12)

设备 OS 有 6 个 NUMA node (online "0-5"), 对应两颗芯各三段:

| node | 容量 | 归属 |
|---|---|---|
| 0 / 1 | 42.8 / 42.2 GB | 芯 0 / 芯 1 的主内存池 (GM 同池) |
| 2 / 3 | 各 4 GB | 芯 0 / 芯 1 的 p2p-mem-cfg 预留区 (BAR 拷贝) |
| 4 / 5 | 各 432 MB | 芯 0 / 芯 1 的系统区 |

- **CPU 物理上可以用对方芯的内存**: 把芯 0 的 GM 吃光 (node0 MemFree 只剩 ~200MB) 后, dev0 任务 malloc 8GB 全部落到 node1 (对方芯, MemFree −8208MB), 读写正常 — **远端读 4.1 GB/s / 写 5.1 GB/s** (本地 6.7 / 23.6); 跨芯 CPU 互联真实存在, 虽然 DMA 层 P2P 是禁的 ([310P-PERFORMANCE.md](310P-PERFORMANCE.md) 第 6 节)
- 但没有定向手段: `set_mempolicy`/`get_mempolicy` 被 seccomp 拦 (-1), 落点只能靠"本地吃光自动溢出"; malloc 默认本地优先
- ⚠️ **绝对不要在 AICPU 任务里解引用另一个 device 的 GM 指针** (aclrtMalloc 的 VA 是按 device 的地址空间): 不是 SIGSEGV 而是**总线级挂死** — 任务永久卡住, 28 秒后看门狗杀进程, 一切连坐 (实测复现 3 次, 其中一次是缓冲误分配在对方芯上的乌龙)。SIGSEGV 捕获机制对普通野指针 (如地址 16) 工作正常, 对这种挂死无效
- `sigaction` + `sigsetjmp/siglongjmp` 在 kernel 里可用, 可以把野指针访问变成可恢复错误

### 9.2 远端内存保持与跨芯桥 (aicpu_tests/13, 17; 完整排查记录见 [310P-CPU-LIMITS.md](310P-CPU-LIMITS.md))

- **"占满本地→分配→释放占位"借不长远端内存**: numa_balancing=1 (且 set_mempolicy 被禁), 本地腾出空间后内核自动把远端页迁回本地。17 的对照实测: 释放占位后 2GB 中只剩 65536 页 (~256MB) 还在 node1, 其余全部回流
- **但"保持本芯占满"可以稳定使用另一芯内存 (aicpu_tests/17)**: 本芯 GM 占位不释放期间, 远端分配及后续多轮读写不会回迁 — 初始和最终 `N0=278 N1=524011` 完全一致 (2GB, 524288 页, 少量系统页差)。用法: ① host 用 aclrtMalloc 吃满本芯 GM; ② AICPU 用普通匿名 `mmap` 分配并触碰目标内存, 自然溢到 node1; ③ 整个使用周期都保持占位, 最后先 `munmap` 远端再释放占位。代价是必须一直占着本芯 GM, 不适合同时需要本芯大量空闲内存的场景
- **应用场景限制**: 当前主要需求是 host 向多张 300I Duo 广播内容、再统一收集结果, 同一张卡两个芯之间直接通信的收益很有限。不要为了"卡内跨芯"单独设计数据通路; 上述保持方案只推荐给确实需要长期驻留另一芯大缓冲的场景
- 其它定向手段实测均不可用: `mbind`/`move_pages`/`set_mempolicy_home_node`/`mlock`/`mlock2` 全 EPERM; `MAP_LOCKED` 不生效 (`smaps Locked=0` 且仍回迁); `prlimit64` 提额也 EPERM; `sched_setaffinity` 切到另一芯 CPU 同样 EPERM
- **两颗芯的任务跑在两个独立的 cust 进程里** (pid 不同), 且沙箱堵死了所有进程间共享通道: shm_open 失败、全文件系统只读 (/dev/shm /tmp /var/tmp /run 都建不了文件)、SysV shmget 失败 — **纯 AICPU 的跨芯桥 (A↔共享内存↔B) 不可行**
- 跨芯 core↔core 同步的实用通道是 **host 用 BAR MMIO 当中继**: core0 写本芯 GM 标志 → host BAR 轮询读到 → BAR 写入芯 1 GM → core1 (dcci 轮询) 应答原路返回, 实测 **端到端往返 4.1 µs** (单程 ~2µs; 对照纯 memcpy 中转的小包往返 ~19µs)。AICPU 在这条链路上帮不上忙

## 10. 单核算力与缓存层级 (aicpu_tests/14, 对照 EPYC 9115)

同一份 -O2 C++ 代码两侧各跑一遍 (AICPU = TaiShan V200M @1.9GHz; 对照 host 单核 = EPYC 9115, 睿频 ~4.1GHz), 校验值逐位核对:

| 负载 | AICPU ms | EPYC ms | EPYC 快 |
|---|---|---|---|
| 整数依赖链 xorshift 2e8 | 632 | 290 | 2.18x |
| 分支密集 collatz | 39.8 | 18.1 | 2.20x |
| std::sort 1M u32 | 111 | 58 | 1.90x |
| FNV-1a 哈希 256MB (L1 常驻) | 691 | 253 | 2.73x |
| 递归 fib(35) | 53 | 19 | 2.78x |
| FP double 依赖链 2e8 | 422 | 290 | 1.45x |
| FP 8 路独立乘加 2e8 | 60 | 36 | 1.64x |
| libm sin/cos 2e6 | 77 | 33 | 2.33x |
| 矩阵乘 64³×200 (可向量化) | 50 | 13 | 3.85x |

- **单核 ≈ EPYC 9115 单核的 40~50%**, 大部分项的差距就是频率比 (4.1/1.9 ≈ 2.16): 标量 IPC 与 Zen5 同量级, 远好于 "cortex-a55 编译目标"给人的预期; 吃亏最多的是可向量化负载 (SIMD 宽度) 和纯字节流
- FP 依赖链两侧校验不等: aarch64 侧融合成 fmadd (单次舍入), x86 侧 mul+add 分开舍入 — 跨平台浮点逐位对齐时注意 FMA 收缩差异 (`-ffp-contract`)

缓存层级 (指针追逐, 随机环, ns/跳; sysfs 只报了 L1 D/I 私有 + 一个 "0-15 共享"的 L2 且无 size, 以实测为准):

| 工作集 | AICPU | EPYC | | 工作集 | AICPU | EPYC |
|---|---|---|---|---|---|---|
| ≤64KB | 2.7 (≈5 周期) | 1.2 | | 1MB | 26 | 5.3 |
| 96~384KB | 4.0~7.8 | 2.5~3.4 | | 2~4MB | 35~59 | 9~11 |
| 512~768KB | 13~21 | 3.9~4.7 | | 8~32MB | 114~158 | 12~16 |
| | | | | 64MB | **182 (DRAM)** | 71 (DRAM) |

- 解读: **L1d = 64KB @ ~2.7ns**; L2 (私有) 容量 ~384-512KB、延迟 ~4-8ns; 512KB 以上进入片上系统缓存, 1-4MB 区间 26-59ns, 8MB 以上基本打穿; **DRAM 随机延迟 ~180ns** (EPYC 71ns)。AI Core 侧测到的 ≥16MB 共享缓存 (310P-PERFORMANCE 第 3 节) 对 CPU 随机访问的有效容量明显更小 (~4MB 量级)
- 单核顺序读带宽: L1 35 GB/s, L2 ~25, 1MB 14, DRAM ~7 GB/s (EPYC 对应 65/65/65/49)

## 11. 工具链坑

1. **非 kernel 函数里写 `delete` 会让 bisheng 直接段错误** (clang 插件 bug); 用 static 存储或放 kernel 函数内绕开
2. `.aicpu` 是双 pass 编译 (host + device), `#include <arm_neon.h>` 必须用 `#if defined(__aarch64__) && defined(__ARM_NEON)` 守护, 否则 host pass 报 soft-float ABI 错
3. gcc 7.3 的 libstdc++ 下 `_Exit`、initializer_list for-range 等都要显式 include 对应头文件 (`<cstdlib>`、`<initializer_list>`), 平时被连带包含的这里不会
4. host 侧 `.asc` 链接数学函数要显式 `target_link_libraries(... m)`
5. `aclrtSynchronizeStreamWithTimeout` 超时返回 507006/507046; `ACL_ERROR_WAIT_TIMEOUT` 宏在本版本头文件里不存在
6. **-O2 会把 malloc+free 成对调用、写给死缓冲的 memset 整段消除** (最初内存测试全测出 0): 所有分配/触碰路径必须加逃逸屏障 `asm volatile("" :: "r"(p) : "memory")`, 或让数据真正流出到 out
7. **`AscendC::printf` 的 `%s` 会把整行静默吞掉** (只支持数值类格式): 字符串内容要写进 GM 缓冲由 host 打印

## 12. 测试代码索引

| 目录 | 内容 |
|---|---|
| [aicpu_tests/01_cpp_basic](../aicpu_tests/01_cpp_basic) | 任意 C++ 验证 (STL/malloc/libm/递归, host 对照) + `<<<N>>>` 语义探测 |
| [aicpu_tests/02_parallel](../aicpu_tests/02_parallel) | 并行扩展性 N=1~20 + 双芯同时满载 |
| [aicpu_tests/03_watchdog](../aicpu_tests/03_watchdog) | 看门狗绕法矩阵 (env/setop/手动 launch 带超时属性) + 三种强停 API + 标志位自退 |
| [aicpu_tests/04_pthread](../aicpu_tests/04_pthread) | kernel 内 pthread_create (负结果: EPERM) |
| [aicpu_tests/05_lease](../aicpu_tests/05_lease) | 续租模式常驻 (20s 自退 + 立即续发, 换代空窗测量) |
| [aicpu_tests/06_core_pingpong](../aicpu_tests/06_core_pingpong) | AICPU ↔ AI Core GM 标志位 ping-pong 延迟 |
| [aicpu_tests/07_host_comm](../aicpu_tests/07_host_comm) | host ↔ AICPU 通信 (memcpy 路 + BAR MMIO 纯内存路) |
| [aicpu_tests/08_bandwidth](../aicpu_tests/08_bandwidth) | AICPU 读写显存带宽 (朴素/NEON+预取/多任务并行) |
| [aicpu_tests/09_clock](../aicpu_tests/09_clock) | 取时间速率 (clock_gettime/gettimeofday vDSO, cntvct_el0 直读) |
| [aicpu_tests/10_submit](../aicpu_tests/10_submit) | 任务提交开销 5 种模式 (串行阻塞/7 流窗口/7 线程串行/单流狂发限池/7 线程狂发) |
| [aicpu_tests/11_memory](../aicpu_tests/11_memory) | AICPU 侧内存: 1:1 验证 / GM 占满场景 / malloc 速度 / 缺页 / overcommit / 并发分配 |
| [aicpu_tests/12_crossdie](../aicpu_tests/12_crossdie) | NUMA 拓扑 / 跨芯内存 (spill 落点+远端带宽) / 跨芯 GM 指针挂死复现 / SIGSEGV 捕获 |
| [aicpu_tests/13_bridge](../aicpu_tests/13_bridge) | 远端页迁回验证 / cust 进程隔离与共享通道探测 (全禁) / core↔core 跨芯 host-BAR 中继 4.1µs |
| [aicpu_tests/14_cpubench](../aicpu_tests/14_cpubench) | 单核纯算力 9 项 vs EPYC 9115 / 指针追逐缓存层级 / 分级读带宽 |
| [aicpu_tests/15_watchdog_selfpatch](../aicpu_tests/15_watchdog_selfpatch) | 驱动 rootfs 看门狗指令定位 + 当前 cust 进程运行时定点 patch, 45/120 秒存活验证 |
| [aicpu_tests/16_orphan_cleanup](../aicpu_tests/16_orphan_cleanup) | 关闭看门狗后 host `_Exit` 异常退出: 数秒内自动清理 AICPU 任务, 新进程恢复正常 |
| [aicpu_tests/17_numa_hold](../aicpu_tests/17_numa_hold) | 跨芯内存对照: 释放本芯占位会回迁, 保持占满则 N0/N1 完全稳定 |

运行方式 (每个目录相同): `CANN_HOME` 指向新布局 CANN (默认 `/usr/local/Ascend/cann`), 可选 `CMAKE_BIN` 指定 cmake, 然后 `./compile.sh && ./run.sh`。各目录的 `run*.log` 是本次实测的原始输出。
