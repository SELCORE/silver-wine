/* strguard: strlen, memchr and memcmp from the C runtime against plain loops, with the data touching a PAGE_NOACCESS
 * page on either side: strings that end at the last byte before one or start at the first byte after one, every
 * alignment 0-15, lengths 0-300 (and some large), memchr with the byte at every position or absent, memcmp with the
 * first difference at every position. Controls: "strguard over" reads 16 bytes past a string (must crash), "strguard
 * wrong" uses a strlen that is wrong for lengths 17-31 (must report FAIL). */
#include <windows.h>
#include <stdio.h>
#include <string.h>
typedef size_t (*sl_t)(const char *); typedef void *(*mc_t)(const void *, int, size_t); typedef int (*cm_t)(const void *, const void *, size_t);
static size_t ref_strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static size_t over_strlen(const char *s) { volatile char x = s[ref_strlen(s) + 16]; (void)x; return ref_strlen(s); }
static size_t wrong_strlen(const char *s) { size_t n = ref_strlen(s); return n > 16 && n < 32 ? n - 1 : n; }
static const void *ref_memchr(const void *p, int c, size_t n) { const unsigned char *q = p; for (size_t i = 0; i < n; i++) if (q[i] == (unsigned char)c) return q + i; return 0; }
static int sgn(int x) { return (x > 0) - (x < 0); }
static int ref_memcmp(const void *a, const void *b, size_t n) { const unsigned char *p = a, *q = b; for (size_t i = 0; i < n; i++) if (p[i] != q[i]) return p[i] > q[i] ? 1 : -1; return 0; }
#define RW (64 * 1024)
static unsigned char *region(void) { DWORD o; unsigned char *a = VirtualAlloc(0, RW + 8192, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE); VirtualProtect(a, 4096, PAGE_NOACCESS, &o); VirtualProtect(a + 4096 + RW, 4096, PAGE_NOACCESS, &o); return a + 4096; }
int main(int argc, char **argv)
{
    volatile sl_t sl = argc > 1 && !strcmp(argv[1], "over") ? over_strlen : argc > 1 && !strcmp(argv[1], "wrong") ? wrong_strlen : strlen;
    volatile mc_t mc = (mc_t)memchr; volatile cm_t cm = memcmp;
    unsigned char *A = region(), *B = region(); long checks = 0, bad = 0; setvbuf(stdout, 0, _IONBF, 0);
    static const size_t big[] = { 1000, 4095, 4096, 4097, 20000 };
    for (size_t k = 0; k < 301 + 5; k++) {
        size_t n = k < 301 ? k : big[k - 301];
        for (int al = 0; al < 16; al++) {
            /* start: string at A+al (first bytes after the guard page, alignment al); end: string ends at the last byte */
            unsigned char *st[2] = { A + al, A + RW - n - 1 }; /* the end case has its alignment fixed by n */
            for (int e = 0; e < 2; e++) {
                unsigned char *s = st[e];
                if (e == 1 && al) continue;
                memset(A, 'x', RW); s[n] = 0; /* for e == 1 the NUL is the very last byte */
                if (sl((char *)s) != n) { if (bad++ < 5) printf("FAIL strlen n %zu align %d end %d\n", n, al, e); } checks++;
                /* memchr over exactly n bytes ending at the region end or starting at its start */
                unsigned char *m = e ? A + RW - n : A + al;
                memset(m, 'x', n);
                if (mc(m, 'y', n) != 0) { if (bad++ < 5) printf("FAIL memchr absent n %zu\n", n); } checks++;
                for (size_t pos = 0; pos < n; pos += (n > 300 ? 97 : 1)) {
                    m[pos] = 'y'; if (mc(m, 'y', n) != ref_memchr(m, 'y', n)) { if (bad++ < 5) printf("FAIL memchr n %zu pos %zu\n", n, pos); } m[pos] = 'x'; checks++;
                }
                if (n && mc(m, 'x', n - 1 + 1) != m) { if (bad++ < 5) printf("FAIL memchr first\n"); }
                /* memcmp: B holds a copy at the other edge, differences at every position */
                unsigned char *b = e ? B + al : B + RW - n;
                memcpy(b, m, n);
                if (sgn(cm(m, b, n)) != 0) { if (bad++ < 5) printf("FAIL memcmp equal n %zu\n", n); } checks++;
                for (size_t pos = 0; pos < n; pos += (n > 300 ? 97 : 1)) {
                    b[pos] = 'w'; if (sgn(cm(m, b, n)) != ref_memcmp(m, b, n)) { if (bad++ < 5) printf("FAIL memcmp n %zu pos %zu\n", n, pos); }
                    b[pos] = 'z'; if (sgn(cm(m, b, n)) != ref_memcmp(m, b, n)) { if (bad++ < 5) printf("FAIL memcmp n %zu pos %zu\n", n, pos); }
                    b[pos] = m[pos]; checks += 2;
                }
            }
        }
    }
    printf("%ld checks, %ld wrong\n%s\n", checks, bad, bad ? "FAIL" : "ok"); return bad != 0;
}
