#ifndef ARGS_H_05
#define ARGS_H_05
#include <cstdint>

// flags 页布局 (int32, 槽间隔 64B): [0]=cmd (host→aicpu), [16]=resp (aicpu→host), [32]=stop
struct SrvArgs {
    int32_t* flags;
    uint64_t* status; // [0]=心跳ns [1]=已回应条数
    uint64_t use_civac;
};
#endif
