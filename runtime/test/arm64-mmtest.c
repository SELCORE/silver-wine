/* mmtest: memmove/memcpy through the C runtime against a byte loop: sizes 0-300 and some large ones, source and
 * destination offsets that overlap either way, with guard bytes around the destination. */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
typedef void *(*mv_t)(void *, const void *, size_t);
static unsigned char buf[1 << 18], ref[1 << 18];
static void *broken(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
int main(int argc, char **argv)
{
    volatile mv_t mv = argc > 1 ? broken : memmove, cp = memcpy; /* "mmtest broken": a forward-only loop, must fail */ long bad = 0, runs = 0;
    static const size_t big[] = { 511, 512, 513, 1000, 4095, 4096, 4097, 65535, 65536, 65600, 100003 };
    for (int pass = 0; pass < 2; pass++)
    for (size_t k = 0; k < 301 + 11; k++) {
        size_t n = k < 301 ? k : big[k - 301];
        for (int so = 0; so < 18; so++)
        for (int delta = -80; delta <= 80; delta += (n > 1000 ? 7 : 1)) {
            size_t s = 4096 + so, d = s + delta;
            for (size_t i = 0; i < n + 8400; i++) buf[i] = ref[i] = (unsigned char)(i * 131 + n + delta);
            if (pass == 0) mv(buf + d, buf + s, n);
            else if (delta >= (long)n || -delta >= (long)n) cp(buf + d, buf + s, n); else continue;
            if (d < s) for (size_t i = 0; i < n; i++) ref[d + i] = ref[s + i];
            else for (size_t i = n; i--;) ref[d + i] = ref[s + i];
            runs++;
            if (memcmp(buf, ref, n + 8400)) { if (bad++ < 5) printf("FAIL %s n %zu src+%d delta %d\n", pass ? "memcpy" : "memmove", n, so, delta); }
        }
    }
    printf("%ld runs, %ld wrong\n%s\n", runs, bad, bad ? "FAIL" : "ok"); return bad != 0;
}
