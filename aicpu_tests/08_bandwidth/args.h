#ifndef ARGS_H_06
#define ARGS_H_06
#include <cstdint>

#define BW_MAX_INST 8

struct BwSlot {
    uint64_t t0, t1, sink;
};

struct BwArgs {
    uint8_t* buf;
    uint64_t bytes; // 总字节数, 按实例数均分
    uint64_t mode; // 0=朴素u64读 1=NEON+预取读 2=NEON写
    uint64_t reps;
    uint64_t ninst;
    uint64_t* counter;
    BwSlot* slots;
};
#endif
