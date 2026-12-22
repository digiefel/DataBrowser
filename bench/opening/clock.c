// The time of each garbage collection, and the clock that Julia's profiler puts in its samples.
//     cc -O2 -shared -fPIC -o libclock.so clock.c     (libclock.dylib on macOS)
#include <stdint.h>
#include <time.h>
#define N 100000
static uint64_t begins[N], ends[N];
static int count = 0;
static uint64_t now(void) { struct timespec t; clock_gettime(CLOCK_REALTIME, &t); return (uint64_t)t.tv_sec * 1000000000ull + t.tv_nsec; }
void pre_gc(int full) { if (count < N) begins[count] = now(); }
void post_gc(int full) { if (count < N) { ends[count] = now(); count++; } }
int gc_count(void) { return count; }
uint64_t gc_begin(int i) { return begins[i]; }
uint64_t gc_end(int i) { return ends[i]; }
uint64_t cycles(void) {
#if defined(__aarch64__)
    uint64_t v; __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v)); return v;
#else
    uint32_t lo, hi; __asm__ volatile("rdtsc" : "=a"(lo), "=d"(hi)); return ((uint64_t)hi << 32) | lo;
#endif
}
