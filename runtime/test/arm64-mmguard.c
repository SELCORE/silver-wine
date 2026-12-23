/* mmguard: memmove/memcpy never touch a byte outside source and destination. Both sit at the very start or the very
 * end of a read-write region between PAGE_NOACCESS pages, all sizes 0-300 and some large ones, copies either way and
 * overlapping. "mmguard over" reads 16 bytes past the source on purpose and must crash (the control). */
#include <windows.h>
#include <stdio.h>
#include <string.h>
typedef void *(*mv_t)(void *, const void *, size_t);
#define RW (128 * 1024)
static void *over(void *d, const void *s, size_t n) { volatile unsigned char x = ((const unsigned char *)s)[n + 15]; (void)x; return memmove(d, s, n); }
int main(int argc, char **argv)
{
    volatile mv_t mv = argc > 1 ? over : memmove, cp = memcpy; long runs = 0; DWORD o;
    static const size_t big[] = { 511, 512, 513, 1000, 4095, 4096, 4097, 30000, 65535 };
    unsigned char *a = VirtualAlloc(0, RW + 2 * 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE), *b = VirtualAlloc(0, RW + 2 * 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    VirtualProtect(a, 4096, PAGE_NOACCESS, &o); VirtualProtect(a + 4096 + RW, 4096, PAGE_NOACCESS, &o);
    VirtualProtect(b, 4096, PAGE_NOACCESS, &o); VirtualProtect(b + 4096 + RW, 4096, PAGE_NOACCESS, &o);
    unsigned char *A = a + 4096, *B = b + 4096; setvbuf(stdout, 0, _IONBF, 0);
    for (size_t k = 0; k < 301 + 9; k++) {
        size_t n = k < 301 ? k : big[k - 301];
        for (int j = 0; j < 8; j++) memset(A, j, RW);
        /* separate buffers: source and destination at the start or the end of their regions */
        unsigned char *ss[2] = { A, A + RW - n }, *dd[2] = { B, B + RW - n };
        for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++) { mv(dd[j], ss[i], n); cp(dd[j], ss[i], n); runs += 2; if (memcmp(dd[j], ss[i], n)) { printf("FAIL n %zu\n", n); return 1; } }
        /* overlapping, inside one region, touching its start or its end, both directions */
        if (n + 80 <= RW) for (int dl = 1; dl <= 80; dl += (n > 1000 ? 13 : 1)) {
            mv(A + dl, A, n); mv(A, A + dl, n); mv(A + RW - n - dl, A + RW - n, n); mv(A + RW - n, A + RW - n - dl, n); runs += 4;
        }
    }
    printf("%ld copies at region edges, no fault\nok\n", runs); return 0;
}
