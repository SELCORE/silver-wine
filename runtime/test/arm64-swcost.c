/* arm64-swcost <shape> <where> [passes]: run time of x86 code run from a view that another view of the same section can
 * write (Wine's MemoryWineSharedWrite answers yes, see patches/arm64/own/wine/0011), against the same code elsewhere.
 * The code is made at run time, so every shape has the same instructions in the same order; only the block boundaries
 * differ. 2048 functions of about 64 instructions each (adds on two registers in turn), aligned to 512 bytes (no function crosses a page). One pass calls
 * each function once; the first pass translates, the later passes only run. Prints the time of every later pass, the
 * median, and a check value that must be the same in every arm of a shape.
 *   shape  long   one block of 63 adds and ret per function
 *          mid    blocks of 5 adds and a jmp to the next instruction (jmp +0 ends a block), 6.4 instructions a block
 *          short  blocks of 1 add and a jmp +0, 2 instructions a block
 *          loop   per function a loop of 3 adds, dec ecx and jnz run 16 times (the loop head is a block start), and
 *                 the rest straight: the cost of a check at every iteration of a hot loop
 *   where  alias  the code runs from a view that can write too (as a game's JIT does), with a second writable view
 *          ro     the code runs from a read-only executable view, with a second writable view
 *          priv   private executable memory (no second view)
 * With this repo alone, compare WINE_SILVER_SHARED_WRITE=1 (fex checks the alias view's code before every instruction)
 * against unset (not checked), and alias against priv, interleaved. The numbers in docs/ARM64.md also have a check at
 * every block start and the check off with the class on: those were switches of a local counter build of fex
 * (FEX_SILVER_BLOCK_CHECK, FEX_SILVER_NO_SHARED_CHECK) and are not part of the patches here. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#define NFN 2048
#define FNSZ 512
typedef unsigned (*fn)(unsigned);
/* add eax, imm8 or add edx, imm8 in turn: two chains, so the code isn't bound by one add's latency alone */
static uint8_t *emit_add(uint8_t *p, int k){ p[0] = 0x83; p[1] = k & 1 ? 0xc2 : 0xc0; p[2] = (uint8_t)(1 + (k * 7) % 100); return p + 3; }
static uint8_t *emit_jmp0(uint8_t *p){ p[0] = 0xeb; p[1] = 0x00; return p + 2; }                                          /* jmp +0 */
static void make(uint8_t *base, const char *shape){
  for (int f = 0; f < NFN; f++) {
    uint8_t *p = base + f * FNSZ;
    p[0] = 0x89; p[1] = 0xc8; p[2] = 0x89; p[3] = 0xca; p += 4;                               /* mov eax, ecx; mov edx, ecx */
    if (!strcmp(shape, "loop")) {
      p[0] = 0xb9; p[1] = 16; p[2] = p[3] = p[4] = 0; p += 5;                                  /* mov ecx, 16 */
      uint8_t *top = p;
      for (int k = 0; k < 3; k++) p = emit_add(p, f + k);
      p[0] = 0xff; p[1] = 0xc9; p += 2;                                                        /* dec ecx */
      p[0] = 0x75; p[1] = (uint8_t)(top - (p + 2)); p += 2;                                     /* jnz top */
      for (int k = 0; k < 56; k++) p = emit_add(p, f + k);
    } else {
      int every = !strcmp(shape, "mid") ? 5 : !strcmp(shape, "short") ? 1 : 0, n = 0;
      for (int k = 0; n < 63; k++) {
        p = emit_add(p, f + k); n++;
        if (every && (k + 1) % every == 0 && n < 63) { p = emit_jmp0(p); n++; }
      }
    }
    p[0] = 0x01; p[1] = 0xd0; p[2] = 0xc3; p += 3;                                              /* add eax, edx; ret */
  }
}
static int cmpd(const void *a, const void *b){ double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
int main(int argc, char **argv){
  const char *shape = argc > 1 ? argv[1] : "mid", *where = argc > 2 ? argv[2] : "alias";
  int passes = argc > 3 ? atoi(argv[3]) : 40;
  if (passes < 3 || passes > 1000) passes = 40;
  SIZE_T size = (SIZE_T)NFN * FNSZ;
  uint8_t *w, *x;
  if (!strcmp(where, "priv")) {
    w = x = VirtualAlloc(0, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!w) { printf("alloc failed %lu\n", GetLastError()); return 2; }
    make(w, shape); DWORD o; VirtualProtect(x, size, PAGE_EXECUTE_READ, &o);
  } else {
    HANDLE m = CreateFileMappingA(INVALID_HANDLE_VALUE, 0, PAGE_EXECUTE_READWRITE, 0, (DWORD)size, 0);
    w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0, 0);
    x = MapViewOfFile(m, (!strcmp(where, "alias") ? FILE_MAP_WRITE : FILE_MAP_READ) | FILE_MAP_EXECUTE, 0, 0, 0);
    if (!w || !x) { printf("map failed %lu\n", GetLastError()); return 2; }
    make(w, shape);
  }
  LARGE_INTEGER f, a, b; QueryPerformanceFrequency(&f);
  double *t = malloc(sizeof(double) * passes); unsigned check = 0;
  for (int p = 0; p <= passes; p++) {
    unsigned v = 0;
    QueryPerformanceCounter(&a);
    for (int r = 0; r < 8; r++) for (int i = 0; i < NFN; i++) v += ((fn)(x + i * FNSZ))(v);
    QueryPerformanceCounter(&b);
    double s = (double)(b.QuadPart - a.QuadPart) / f.QuadPart;
    if (p == 0) { printf("shape %s where %s first pass %.4f s\n", shape, where, s); check = v; continue; }
    if (v != check) { printf("check value changed in pass %d: %08x vs %08x\n", p, v, check); return 1; }
    t[p - 1] = s;
  }
  printf("passes");
  for (int p = 0; p < passes; p++) printf(" %.5f", t[p]);
  qsort(t, passes, sizeof *t, cmpd);
  printf("\nshape %s where %s median %.5f s min %.5f max %.5f (%d passes of %d calls) check %08x\n", shape, where,
         t[passes / 2], t[0], t[passes - 1], passes, NFN * 8, check);
  return 0;
}
