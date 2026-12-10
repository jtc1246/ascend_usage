#ifndef ARGS_H_09
#define ARGS_H_09
#include <cstdint>

struct PatchArgs {
    uint64_t* ctrl; // [0]=停止标志
    uint64_t* status; // 状态与心跳, 下标见 kernel/main
};
#endif
