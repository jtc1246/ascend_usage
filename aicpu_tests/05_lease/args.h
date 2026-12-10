#ifndef ARGS_H_03E
#define ARGS_H_03E
#include <cstdint>

struct LeaseArgs {
    uint64_t* ctrl; // [0]=停止标志
    uint64_t* status; // [0]=心跳ns [1]=本代开始ns [2]=本代结束ns [3]=代号
    uint64_t lease_ns; // 本代最长存活
    uint64_t gen;
};
#endif
