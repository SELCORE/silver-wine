/* arm64-hostgrain <case>: does an untrap of one 4 KiB page open the other pages of its 16 KiB host page to writes that
 * FEX no longer sees? x86 code on one RWX allocation, changed with no FlushInstructionCache, as x86 allows.
 *
 * Why it can happen (READ, 2026-12-24): FEX write-protects the pages it compiled code from and keeps that list at 4 KiB
 * (FEX_PAGE_SIZE). Wine keeps 4 KiB page protections, but on Apple Silicon a host page is 16 KiB, and Wine gives the host
 * page the union of its four pages' protections (get_host_page_vprot, mprotect_range in ntdll/unix/virtual.c). FEX's
 * first compile from a writable region traps the whole region (TrackExecutableMapping). A write fault on one page then
 * makes FEX untrap that page alone, which makes its whole host page writable again, while FEX still counts the other
 * three pages as trapped. A later write to code on one of them takes no fault, and the old code keeps running.
 *
 * Every round uses a fresh 32 KiB RWX allocation (two 16 KiB host pages: 4 KiB pages 0-3 and 4-7). Code is
 * "mov eax, imm32; ret" at a different offset in each round, so no 8-byte slot is written twice and FEX's fallback for
 * pages whose writes keep faulting (128 repeats in a second, then per-instruction checks) never starts.
 *   c  control: code A on page 1, call it, write code B there, call: must return B.
 *   h  the hole: as c, but first a data write to page 2 (same host page), then write B on page 1 and call.
 *   g  grain control: as h, but the data write goes to page 4 (the next host page): must return B.
 *   m  the mirror: code on pages 1 and 2, both called. Write B2 on page 2, then B1 on page 1, then call page 1, then
 *      page 2. Says whether an untrap caused by a code write opens its neighbours the same way (page 2 is the control).
 *
 * PREDICTION, written before any run (on a 16 KiB host page, a6-beta13 and every arm64 package so far):
 *   c  stale 0 of 200;  h  stale 200 of 200;  g  stale 0 of 200;  m  page 1 stale 200 of 200, page 2 stale 0 of 200.
 * How to read it:
 *   - h stale, g not, c not: the hole is real and its grain is the host page.
 *   - h not stale: the union reading above is wrong somewhere; find where (does the data write fault at all, what host
 *     protection page 1 has after it), not a second theory.
 *   - c stale: FEX's trap of a page never worked here (the whole-region trap assumption is wrong too).
 *   - g stale: the grain is larger than the host page, or something else opens the page.
 * Prints one line per case with the counts and "done" when nothing was stale; exits 1 when anything was stale. */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
typedef int (*ifn)(void);
#define PG 4096
#define ROUNDS 200
static void put(volatile uint8_t *p, int v){ p[0] = 0xb8; memcpy((void *)(p + 1), &v, 4); p[5] = 0xc3; }   /* mov eax, v; ret */
static int call(volatile uint8_t *p){ return ((ifn)(uintptr_t)p)(); }
int main(int argc, char **argv){
  char c = argc > 1 ? argv[1][0] : 'c';
  int bad = 0, bad2 = 0, n = 0;
  if (!strchr("chgm", c) || argc > 2) { printf("usage: hostgrain c|h|g|m\n"); return 2; }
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
    if (c == 'g') b[4 * PG + off + 8] = 1;                   /* data write, page 4, next host page */
    if (c == 'm') {
      put(p2, a + 1);
      if (call(p2) != a + 1) { printf("round %d: first call of page 2 wrong\n", r); return 2; }
      put(p2, v + 1);                                        /* code write to page 2: fault, untrap */
    }
    put(p1, v);
    n++;
    bad += call(p1) != v;
    if (c == 'm') bad2 += call(p2) != v + 1;
    VirtualFree((void *)b, 0, MEM_RELEASE);
  }
  if (c == 'm') printf("case m page 1 stale %d of %d, page 2 stale %d of %d\n", bad, n, bad2, n);
  else printf("case %c stale %d of %d\n", c, bad, n);
  if (bad || bad2) return 1;
  printf("done\n");
  return 0;
}
