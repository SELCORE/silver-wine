/* cpysz: memcpy speed by size through the C runtime (Wine's on ARM64EC, libc natively). ns per call and GB/s, best of 7 */
#ifdef _WIN32
#include <windows.h>
static double now(void) { LARGE_INTEGER f, t; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&t); return (double)t.QuadPart / f.QuadPart; }
#else
#include <time.h>
static double now(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return ts.tv_sec + ts.tv_nsec / 1e9; }
#endif
#include <stdio.h>
#include <string.h>
static unsigned char src[1 << 21], dst[1 << 21];
typedef void *(*cp_t)(void *, const void *, size_t);
int main(int c, char **v)
{
    static const size_t sz[] = { 8, 24, 64, 200, 1024, 4096, 65536, 1 << 20 };
    volatile cp_t cp = memcpy; setvbuf(stdout, 0, _IONBF, 0);
    for (int k = 0; k < 8; k++) {
        size_t n = sz[k]; double best = 1e9;
        for (int r = 0; r < 7; r++) {
            long it = 0; double t0 = now(), t;
            do { for (int j = 0; j < 64; j++) cp(dst + (j & 7) + 1, src + (j & 3), n); it += 64; } while ((t = now()) - t0 < 0.1);
            double ns = (t - t0) / it * 1e9; if (ns < best) best = ns;
        }
        printf("%8zu bytes %9.2f ns %7.1f GB/s\n", n, best, n / best);
    }
    puts("ok"); return 0;
}
