#ifndef ARGS_H_01
#define ARGS_H_01
#include <cstdint>

struct TestOut {
    uint64_t u[16]; // 0:collatz 1:vector 2:map 3:malloc校验 4:耗时ns 5:nproc 6:cpu号 7:fib 8:malloc是否成功
    double d[8]; // 0:sin/cos 累加
};

struct TestArgs {
    TestOut* out;
};

struct ProbeArgs {
    uint64_t* slots; // [0]=调用计数, [1]=保留, [2+i*2]=第i次调用开始ns, [3+i*2]=结束ns
};
#endif
