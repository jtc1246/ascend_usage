#ifndef ARGS_H_11
#define ARGS_H_11
#include <cstdint>

// mode: 0=环境信息 1=大块1:1验证 2=纯栈任务 3=小块malloc 4=malloc速度 5=pagefault 6=overcommit 7=并发malloc
struct MemArgs {
    uint64_t mode;
    uint64_t size;
    uint64_t iters;
    uint64_t* out; // 各 mode 语义见 kernel
    uint64_t* counter; // mode7 分实例号
};
#endif
