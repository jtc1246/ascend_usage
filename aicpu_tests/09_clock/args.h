#ifndef ARGS_H_09
#define ARGS_H_09
#include <cstdint>

struct ClkArgs {
    uint64_t* out; // [0..1]=monotonic ns/次*1000,sink [2..3]=realtime [4..5]=cntvct [6]=cntfrq [7]=cntvct可读 [8..9]=gettimeofday
};
#endif
