#ifndef ARGS_H_14
#define ARGS_H_14
#include <cstdint>

// mode: 0=九项算力 1=指针追逐(size字节) 2=分级读带宽(size字节) 3=sysfs缓存信息(写文本到txt)
struct CArgs {
    uint64_t mode;
    uint64_t size;
    uint64_t* out; // mode0: [i*2]=ns [i*2+1]=校验; mode1: [0]=ps/跳; mode2: [0]=MB/s
    char* txt;
};
#endif
