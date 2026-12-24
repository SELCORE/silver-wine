/* arm64-swrule: what Wine answers to MemoryWineSharedWrite (1100) for views of one section, the rule FEX uses to check
 * code of views another mapping can write (see patches/arm64/own/wine/0011). Each case maps views, asks about the RX view (and
 * runs a little code from it first, as FEX asks when code there is compiled), then unmaps everything.
 * The wanted answer: yes only when another view in this process can write the same file range.
 *   1 three RX pieces of one section side by side (offsets 0, 64K, 128K): no
 *   2 RX and RW views of the same range: yes
 *   3 RX view of 0-64K and RW view of 64K-128K of the same section: no
 *   4 RX and a read-only view of the same range: no
 *   5 RX and a copy-on-write view of the same range (its writes stay private): no
 *   6 RX view of section A and RW view of section B: no
 *   7 RX view asked, then an RW view of the same range made: asked again yes (FEX asks only once, see 0011's notes)
 *   8 one RX view of 192K, asked at its first, middle and last page: no
 * The answer is off unless WINE_SILVER_SHARED_WRITE=1 (or all): then Wine says the class is unknown, as before 0011, and
 * this prints "answer off" and exits 0 at the first query.
 * Prints "case <n> answer <a> want <w> ok|WRONG" and "wrong <k> of 8"; exit 1 if any is wrong. 2 if the query fails. */
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
typedef NTSTATUS (WINAPI *qvm_t)(HANDLE, const void *, int, void *, SIZE_T, SIZE_T *);
static qvm_t qvm; static int wrong, cases;
static int ask(const void *p){ ULONG s = 7; NTSTATUS st = qvm(GetCurrentProcess(), p, 1100, &s, sizeof s, 0);
  if (st == (NTSTATUS)0xc0000003) { printf("answer off (class unknown)\n"); exit(0); }
  if (st) { printf("query failed %08lx\n", (unsigned long)st); exit(2); } return (int)s; }
static void run(uint8_t *x){ ((int (*)(void))x)(); }
static void check(int n, int a, int want){ ++cases; if (a != want) ++wrong; printf("case %d answer %d want %d %s\n", n, a, want, a == want ? "ok" : "WRONG"); }
static HANDLE sec(void){ HANDLE m = CreateFileMappingA(INVALID_HANDLE_VALUE, 0, PAGE_EXECUTE_READWRITE, 0, 0x30000, 0);
  uint8_t *w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0, 0); for (int i = 0; i < 0x30000; i += 0x10000) { w[i] = 0x31; w[i + 1] = 0xc0; w[i + 2] = 0xc3; }
  UnmapViewOfFile(w); return m; }   /* xor eax, eax; ret at the start of every 64K */
static uint8_t *rx(HANDLE m, DWORD off, SIZE_T n, void *at){ return MapViewOfFileEx(m, FILE_MAP_READ | FILE_MAP_EXECUTE, 0, off, n, at); }
int main(void){
  qvm = (qvm_t)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtQueryVirtualMemory");
  HANDLE m = sec(), m2;
  /* 1: pieces side by side at neighbouring addresses (a free 192K range found first) */
  { uint8_t *r = VirtualAlloc(0, 0x30000, MEM_RESERVE, PAGE_NOACCESS); VirtualFree(r, 0, MEM_RELEASE);
    uint8_t *a = rx(m, 0, 0x10000, r), *b = rx(m, 0x10000, 0x10000, r + 0x10000), *c = rx(m, 0x20000, 0x10000, r + 0x20000);
    if (!a || !b || !c) { printf("case 1 maps failed (%p %p %p) %lu\n", a, b, c, GetLastError()); ++wrong; ++cases; }
    else { run(a); run(b); check(1, ask(a) | ask(b) | ask(c), 0); }
    if (a) UnmapViewOfFile(a); if (b) UnmapViewOfFile(b); if (c) UnmapViewOfFile(c); }
  /* 2 */ { uint8_t *x = rx(m, 0, 0x10000, 0), *w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0, 0x10000); run(x); check(2, ask(x), 1); UnmapViewOfFile(w); UnmapViewOfFile(x); }
  /* 3 */ { uint8_t *x = rx(m, 0, 0x10000, 0), *w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0x10000, 0x10000); run(x); check(3, ask(x), 0); UnmapViewOfFile(w); UnmapViewOfFile(x); }
  /* 4 */ { uint8_t *x = rx(m, 0, 0x10000, 0), *r = MapViewOfFile(m, FILE_MAP_READ, 0, 0, 0x10000); run(x); check(4, ask(x), 0); UnmapViewOfFile(r); UnmapViewOfFile(x); }
  /* 5 */ { uint8_t *x = rx(m, 0, 0x10000, 0), *c = MapViewOfFile(m, FILE_MAP_COPY, 0, 0, 0x10000); run(x); check(5, ask(x), 0); UnmapViewOfFile(c); UnmapViewOfFile(x); }
  /* 6 */ { m2 = sec(); uint8_t *x = rx(m, 0, 0x10000, 0), *w = MapViewOfFile(m2, FILE_MAP_WRITE, 0, 0, 0x10000); run(x); check(6, ask(x), 0); UnmapViewOfFile(w); UnmapViewOfFile(x); CloseHandle(m2); }
  /* 7 */ { uint8_t *x = rx(m, 0, 0x10000, 0); run(x); int a0 = ask(x); uint8_t *w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0, 0x10000);
    printf("case 7 before the RW view: %d\n", a0); check(7, ask(x), 1); UnmapViewOfFile(w); UnmapViewOfFile(x); }
  /* 8 */ { uint8_t *x = rx(m, 0, 0x30000, 0); run(x); check(8, ask(x) | ask(x + 0x18000) | ask(x + 0x2f000), 0); UnmapViewOfFile(x); }
  printf("wrong %d of %d\n", wrong, cases); return wrong ? 1 : 0;
}
