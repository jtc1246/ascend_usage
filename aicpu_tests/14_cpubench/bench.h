#ifndef BENCH_H_14
#define BENCH_H_14
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <cmath>
#include <algorithm>

#define B_ESCAPE(p) asm volatile("" :: "r"(p) : "memory")

namespace {
namespace Bench { // 两侧共用的纯计算负载, 返回校验值

uint64_t alu_chain() { // 整数依赖链
    uint64_t x = 0x9E3779B97F4A7C15ull;
    for (uint64_t i = 0; i < 200000000; i++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; }
    return x;
}

uint64_t branches() { // collatz, 分支密集
    uint64_t s = 0;
    for (uint64_t n = 1; n <= 200000; n++) {
        uint64_t x = n;
        while (x != 1) { if (x & 1) x = 3 * x + 1; else x >>= 1; s++; }
    }
    return s;
}

uint32_t* G_sort_buf = nullptr;

void sort_prepare() {
    if (!G_sort_buf) G_sort_buf = (uint32_t*)malloc(4000000);
    uint64_t x = 12345;
    for (int i = 0; i < 1000000; i++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; G_sort_buf[i] = (uint32_t)x; }
    B_ESCAPE(G_sort_buf);
}

uint64_t sort_run() { // std::sort 1M u32
    std::sort(G_sort_buf, G_sort_buf + 1000000);
    uint64_t s = 0;
    for (int i = 0; i < 1000000; i += 1000) s += G_sort_buf[i];
    return s;
}

uint64_t hash_fnv() { // FNV-1a 过 64KB × 4000 (L1 常驻字节流)
    static uint8_t buf[65536];
    for (int i = 0; i < 65536; i++) buf[i] = (uint8_t)(i * 131 + 7);
    B_ESCAPE(buf);
    uint64_t h = 1469598103934665603ull;
    for (int r = 0; r < 4000; r++)
        for (int i = 0; i < 65536; i++) { h ^= buf[i]; h *= 1099511628211ull; }
    return h;
}

uint64_t fib(uint64_t n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

double fp_chain() { // double 依赖链 (FP 延迟)
    double x = 1.0;
    for (int i = 0; i < 200000000; i++) x = x * 1.0000000001 + 1e-10;
    return x;
}

double fp_wide() { // 8 路独立累乘加 (FP 吞吐)
    double a0 = 1, a1 = 1.1, a2 = 1.2, a3 = 1.3, a4 = 1.4, a5 = 1.5, a6 = 1.6, a7 = 1.7;
    const double c = 1.0000000001, d = 1e-10;
    for (int i = 0; i < 25000000; i++) {
        a0 = a0 * c + d; a1 = a1 * c + d; a2 = a2 * c + d; a3 = a3 * c + d;
        a4 = a4 * c + d; a5 = a5 * c + d; a6 = a6 * c + d; a7 = a7 * c + d;
    }
    return a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7;
}

double libm_run() { // sin/cos 2e6
    double s = 0, x = 0;
    for (int i = 0; i < 2000000; i++) { s += sin(x) + cos(x); x += 1e-4; }
    return s;
}

double mm64() { // 64^3 double 矩阵乘 × 200
    static double a[64][64], b[64][64], c[64][64];
    for (int i = 0; i < 64; i++)
        for (int j = 0; j < 64; j++) { a[i][j] = (i * 64.0 + j) * 1e-4; b[i][j] = (j * 64.0 + i) * 1e-4; }
    B_ESCAPE(a);
    double s = 0;
    for (int r = 0; r < 200; r++) {
        for (int i = 0; i < 64; i++)
            for (int j = 0; j < 64; j++) {
                double acc = 0;
                for (int k = 0; k < 64; k++) acc += a[i][k] * b[k][j];
                c[i][j] = acc;
            }
        B_ESCAPE(c);
        s += c[r % 64][(r * 7) % 64];
    }
    return s;
}

// 指针追逐: buf 为 u64 下标数组, 随机单环 (sattolo), 返回 ps/跳
uint64_t chase(uint64_t* buf, uint64_t entries, uint64_t hops, uint64_t* sink, uint64_t (*now_ns)()) {
    uint64_t x = 0xDEADBEEF12345678ull;
    for (uint64_t i = 0; i < entries; i++) buf[i] = i;
    for (uint64_t i = entries - 1; i >= 1; i--) { // sattolo: 保证单环
        x ^= x << 13; x ^= x >> 7; x ^= x << 17;
        uint64_t j = x % i;
        uint64_t t = buf[i]; buf[i] = buf[j]; buf[j] = t;
    }
    B_ESCAPE(buf);
    volatile uint64_t* vbuf = buf;
    uint64_t idx = 0;
    for (uint64_t i = 0; i < hops / 10; i++) idx = vbuf[idx]; // 预热
    uint64_t t0 = now_ns();
    for (uint64_t i = 0; i < hops; i++) idx = vbuf[idx];
    uint64_t dt = now_ns() - t0;
    *sink = idx;
    return dt * 1000 / hops;
}

uint64_t read_bw(uint64_t* buf, uint64_t entries, uint64_t total_bytes, uint64_t* sink, uint64_t (*now_ns)()) { // MB/s
    for (uint64_t i = 0; i < entries; i++) buf[i] = i * 0x9E3779B97F4A7C15ull;
    B_ESCAPE(buf);
    uint64_t reps = total_bytes / (entries * 8), acc = 0;
    uint64_t t0 = now_ns();
    for (uint64_t r = 0; r < reps; r++) {
        for (uint64_t i = 0; i + 8 <= entries; i += 8)
            acc ^= buf[i] ^ buf[i + 1] ^ buf[i + 2] ^ buf[i + 3] ^ buf[i + 4] ^ buf[i + 5] ^ buf[i + 6] ^ buf[i + 7];
        B_ESCAPE(&acc);
    }
    uint64_t dt = now_ns() - t0;
    *sink = acc;
    return entries * 8 * reps * 1000 / dt;
}

} // namespace Bench
} // namespace
#endif
