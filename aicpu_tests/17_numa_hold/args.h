#ifndef ARGS_H_17
#define ARGS_H_17
#include <cstdint>
struct HoldArgs {
    uint64_t* out; // [0]=ready [1]=初始N0 [2]=初始N1 [3]=最终N0 [4]=最终N1 [5]=读MB/s [6]=写MB/s [7]=map
    uint64_t size;
    uint64_t* ctrl;
};
#endif
