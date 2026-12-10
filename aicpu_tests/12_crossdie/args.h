#ifndef ARGS_H_12
#define ARGS_H_12
#include <cstdint>

// mode: 0=NUMA信息 1=安全探测读写 2=读带宽+校验和 3=写标记
struct XArgs {
    uint64_t mode;
    uint8_t* ptr;
    uint64_t size;
    uint64_t* out;
};
#endif
