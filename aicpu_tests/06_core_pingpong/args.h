#ifndef ARGS_H_04
#define ARGS_H_04
#include <cstdint>

// flags 布局 (int32, 槽间隔 64B): [0]=aicpu→core 序号, [16]=core→aicpu 序号
struct PPArgs {
    int32_t* flags;
    uint64_t* out; // [0]=总ns [1]=完成轮数 [2]=最小单轮ns [3]=最大单轮ns
    uint64_t rounds;
    uint64_t use_civac;
};
#endif
