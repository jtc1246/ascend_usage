#ifndef ARGS_H_03
#define ARGS_H_03
#include <cstdint>

struct ResArgs {
    uint64_t* ctrl; // [0]=停止标志 (host 写 1)
    uint64_t* status; // [0]=心跳ns [1]=轮询计数 [2]=退出时间ns [3]=最终轮询数
    uint64_t use_civac;
};
#endif
