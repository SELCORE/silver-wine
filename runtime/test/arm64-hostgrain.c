/* arm64-hostgrain <case>: does code rewritten on one 4 KiB page stay seen by FEX when other pages of the same 16 KiB span
 * were written or untrapped first? x86 code on one RWX allocation, changed with no FlushInstructionCache, as x86 allows.
 *
 * Why it was asked: FEX write-protects ("traps") the pages it compiled code from, at 4 KiB (FEX_PAGE_SIZE). Wine keeps
 * 4 KiB page protections and gives a host page the union of the protections of its pages (get_host_page_vprot,
 * mprotect_range in ntdll/unix/virtual.c). On a 16 KiB host page, an untrap of one page would open its neighbours.
 *
 * PREDICTION, written before the first run: c stale 0 of 200; h stale 200 of 200; g stale 0 of 200; m page 1 stale 200 of
 * 200, page 2 stale 0 of 200.
 * MEASURED on a6-beta13 (2026-12-24, twice): 0 of 200 stale in all four cases. The prediction was wrong because its premise
 * was: Mach9's loader runs with 4 KiB host pages (the cross-architecture-support entitlement, see docs/ARM64.md; Wine's
 * +virtual trace prints "host page size: 4k" in every process of the run), so the union never spans two Windows pages.
 * Case t also showed the second wrong belief: FEX does not trap the whole allocation at the first compile. A VirtualAlloc
 * with PAGE_EXECUTE_READWRITE is known executable from its allocation on, so the lookup cache traps only the page that
 * holds code (QueryExecutableRange never reaches TrackExecutableMapping here). The data writes in h and g take no fault.
 * All four cases must stay clean. A coarser host page would make c itself stale, as the code page's neighbours stay
 * writable and would open it.
 *
 * Every round uses a fresh 32 KiB RWX allocation (4 KiB pages 0-7, 16 KiB aligned). Code is "mov eax, imm32; ret" at a
 * different offset in each round, so no 8-byte slot is written twice and FEX's fallback for pages whose writes keep
 * faulting (128 repeats in a second, then per-instruction checks) never starts.
 *   c  control: code A on page 1, call it, write code B there, call: must return B.
 *   h  as c, but first a data write to page 2 (same 16 KiB span), then write B on page 1 and call.
 *   g  as h, but the data write goes to page 4 (the next 16 KiB span).
 *   m  code on pages 1 and 2, both called. Write B2 on page 2, then B1 on page 1, then call page 1, then page 2.
 *   t  h with each write timed (median of 200, in us): page 4 and page 2 first writes, page 2 again, then page 1. On
 *      a6-beta13: 0.6, 0.6, 0.0 and 20.5 (three runs, page 1 20.5-21.5): only the code page's write takes a trap fault.
 *      Says "took a trap fault" only when page 1 is clearly slower than both plain writes (at least 5 us and 8 times
 *      them), so a lost trap reads "took no trap fault".
 *   v  checks t's verdict rule on fixed timings, a lost trap among them; needs no RWX memory.
 * Prints one line per case with the counts and "done" when nothing was stale; exits 1 when anything was stale. */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
typedef int (*ifn)(void);
#define PG 4096
#define ROUNDS 200
static void put(volatile uint8_t *p, int v){ p[0] = 0xb8; memcpy((void *)(p + 1), &v, 4); p[5] = 0xc3; }   /* mov eax, v; ret */
static int call(volatile uint8_t *p){ return ((ifn)(uintptr_t)p)(); }
static LARGE_INTEGER qf;
static double us(LARGE_INTEGER a, LARGE_INTEGER b){ return (double)(b.QuadPart - a.QuadPart) * 1e6 / (double)qf.QuadPart; }
/* the code page's write took a trap fault: clearly slower than the plain first writes of the data pages. A trap is only
   claimed, never assumed: a lost trap makes page 1 as fast as the plain writes (measured trap: about 20 us, plain 0.6) */
static int took_trap(double m4, double m2, double m1){ double base = m4 > m2 ? m4 : m2; if (base < 0.1) base = 0.1; return m1 >= 5.0 && m1 >= 8 * base; }
static int cmpd(const void *x, const void *y){ double a = *(const double *)x, b = *(const double *)y; return (a > b) - (a < b); }
static double median(double *v, int n){ qsort(v, n, sizeof(*v), cmpd); return v[n / 2]; }
#define TIMED(t, stmt) do { LARGE_INTEGER t0_, t1_; QueryPerformanceCounter(&t0_); stmt; QueryPerformanceCounter(&t1_); t = us(t0_, t1_); } while (0)
int main(int argc, char **argv){
  char c = argc > 1 ? argv[1][0] : 'c';
  int bad = 0, bad2 = 0, n = 0;
  static double t4[ROUNDS], t2[ROUNDS], t2b[ROUNDS], t1[ROUNDS];
  if (!strchr("chgmtv", c) || argc > 2) { printf("usage: hostgrain c|h|g|m|t|v\n"); return 2; }
  QueryPerformanceFrequency(&qf);
  if (c == 'v') {   /* t's verdict on fixed timings: page 4, page 2, page 1 medians and the right answer */
    static const struct { double m4, m2, m1; int trap; } fx[] = {
      {0.6, 0.6, 20.5, 1},   /* a6-beta13 as measured */
      {0.6, 0.6, 0.6, 0},    /* a lost trap: page 1 as fast as the plain writes */
      {0.6, 0.6, 0.0, 0},    /* a lost trap, timer at its floor */
      {0.0, 0.0, 3.0, 0},    /* slower, but not clearly a fault */
      {20.0, 20.0, 21.0, 0}, /* every write slow: nothing says page 1 trapped */
      {0.0, 0.0, 12.0, 1},   /* plain writes under the timer's resolution */
    };
    int wrong = 0, k = (int)(sizeof(fx) / sizeof(fx[0]));
    for (int i = 0; i < k; i++)
      if (took_trap(fx[i].m4, fx[i].m2, fx[i].m1) != fx[i].trap) {
        printf("case v timings %.1f %.1f %.1f: verdict %s, wanted %s\n", fx[i].m4, fx[i].m2, fx[i].m1,
               fx[i].trap ? "no trap" : "trap", fx[i].trap ? "trap" : "no trap");
        wrong++;
      }
    printf("case v verdict checks: %d of %d right\n", k - wrong, k);
    if (wrong) return 1;
    printf("done\n");
    return 0;
  }
  for (int r = 0; r < ROUNDS; r++) {
    volatile uint8_t *b = VirtualAlloc(0, 8 * PG, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!b) { printf("alloc failed %lu\n", GetLastError()); return 2; }
    if ((uintptr_t)b & 0x3fff) { printf("allocation not 16 KiB aligned: %p\n", (void *)b); return 2; }
    size_t off = 16 + 16 * (size_t)r;                       /* < PG for r < 250: a new slot each round */
    volatile uint8_t *p1 = b + PG + off, *p2 = b + 2 * PG + off;
    int a = 2 * r + 1000, v = 2 * r + 1001;                  /* old and new answers, never equal */
    put(p1, a);
    if (call(p1) != a) { printf("round %d: first call wrong\n", r); return 2; }
    if (c == 'h') b[2 * PG + off + 8] = 1;                   /* data write, page 2, same host page */
    if (c == 't') {                                          /* h, with each write timed */
      TIMED(t4[r], b[4 * PG + off + 8] = 1);                 /* data page, never held code: a plain write (measured) */
      TIMED(t2[r], b[2 * PG + off + 8] = 1);                 /* data page next to the code page: plain too (measured) */
      TIMED(t2b[r], b[2 * PG + off + 9] = 1);                /* page 2 again: plain */
      TIMED(t1[r], put(p1, v));                              /* the code page: must take its trap fault */
    }
    if (c == 'g') b[4 * PG + off + 8] = 1;                   /* data write, page 4, next host page */
    if (c == 'm') {
      put(p2, a + 1);
      if (call(p2) != a + 1) { printf("round %d: first call of page 2 wrong\n", r); return 2; }
      put(p2, v + 1);                                        /* code write to page 2: fault, untrap */
    }
    if (c != 't') put(p1, v);
    n++;
    bad += call(p1) != v;
    if (c == 'm') bad2 += call(p2) != v + 1;
    VirtualFree((void *)b, 0, MEM_RELEASE);
  }
  if (c == 't') {
    double m4 = median(t4, n), m2 = median(t2, n), m2b = median(t2b, n), m1 = median(t1, n);
    printf("case t medians in us: page 4 first write %.1f, page 2 first write %.1f, page 2 again %.1f, page 1 after page 2 %.1f\n",
           m4, m2, m2b, m1);
    printf("case t page 1 write %s\n", took_trap(m4, m2, m1) ? "took a trap fault" : "took no trap fault (a lost trap, or a timer too coarse to tell)");
    printf("case t stale %d of %d\n", bad, n);
  }
  else if (c == 'm') printf("case m page 1 stale %d of %d, page 2 stale %d of %d\n", bad, n, bad2, n);
  else printf("case %c stale %d of %d\n", c, bad, n);
  if (bad || bad2) return 1;
  printf("done\n");
  return 0;
}
