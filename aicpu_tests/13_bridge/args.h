#ifndef ARGS_H_13
#define ARGS_H_13
#include <cstdint>

// mode: 0=环境(pid/shm/numa_balancing) 1=桥A(dev0) 2=桥B(dev1) 3=远端内存保持
struct BArgs {
    uint64_t mode;
    int32_t* flags; // 本芯 GM 标志区: [0]=req [16]=resp/ack
    uint64_t rounds;
    uint64_t* out;
    uint64_t* ctrl; // mode3: [0]=ready(task写) [1]=go(host写)
    uint64_t size;
};
#endif
