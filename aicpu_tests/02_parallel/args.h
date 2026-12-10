#ifndef ARGS_H_02
#define ARGS_H_02
#include <cstdint>

#define MAX_INST 32

struct WorkSlot {
    uint64_t t0, t1, cpu, sink;
};

struct WorkArgs {
    uint64_t* counter; // 原子自增分配实例号
    WorkSlot* slots;
    uint64_t iters;
};
#endif
