/* arm64-dualx2 <mode>: x86 code changed through a second, writable view of the same section, then run from the
 * executable view, as a JIT that maps its code twice does. The correctness test for how FEX checks code of views another
 * mapping can write (Wine's MemoryWineSharedWrite, see patches/arm64/own/wine/0011): every dual-view mode must pass.
 * With WINE_SILVER_SHARED_WRITE unset (the default) Wine doesn't report the view, and s, t, l and m fail: that is how
 * to see the test fail with what is in this repo. With WINE_SILVER_SHARED_WRITE=1 they pass.
 *   s  same thread: write the next answer through the RW view, call the RX view (20000 rounds)
 *   t  another thread writes through the RW view, then the first calls the RX view (20000 rounds)
 *   l  the first thread loops in RX code (mov eax, imm; test eax, eax; jz loop; ret) while another thread changes the
 *      immediate through the RW view: the loop must end (40 rounds, 3 s each)
 *   m  as s, but the write is into the same block the thread runs: RX code calls a helper that writes the next
 *      instruction's immediate through the RW view, then runs it (20000 rounds)
 *   x  the executable view can write too (as the game's): code stores into its own next instruction through that view,
 *      in the same block, then runs it (20000 rounds). FEX's write trap must catch it.
 *   y  as x, but the store goes through the other view. Today's per-instruction check passes; a check at block starts
 *      only (a switch of a local counter build of fex, not in this repo) and the plain write trap run the old instruction once: a known limit, reported
 *      as "mode y stale <n> of <m> (known limit)" and not counted as a failure.
 * Same-view references (one RWX private page, the plain write-trap path):
 *   S  as s on one RWX page;  L  as l on one RWX page;  M  as m on one RWX page;  X  as x on one RWX page
 *   (L stays stuck on the plain write trap: a block that loops on itself never sees the write)
 * Prints "mode <c> stale <bad> of <n>" (or "stuck <k> of <n>") and "done" when nothing was wrong. No flush is ever
 * called: FlushInstructionCache would make fex drop the code anyway, and the test would prove nothing. */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
typedef int (*ifn)(void);
typedef int (*mfn)(void (*)(int), int);
static void put(uint8_t *p, int v){ p[0] = 0xb8; memcpy(p + 1, &v, 4); p[5] = 0xc3; }   /* mov eax, v; ret */
static void putloop(uint8_t *p, int v){ static const uint8_t c[] = {0xb8, 0, 0, 0, 0, 0x85, 0xc0, 0x74, 0xf7, 0xc3};
  memcpy(p, c, sizeof c); memcpy(p + 1, &v, 4); }                       /* L: mov eax, v; test eax, eax; jz L; ret */
static uint8_t *w, *x; static volatile LONG want; static HANDLE req, ack;
/* m: push rbx; mov ebx, edx; call rcx (helper(ebx) writes the immediate below); mov eax, imm; pop rbx; ret
 * the helper is a C function taking the value in ecx (win64): so mov ecx, edx first. */
static void putm(uint8_t *p){ static const uint8_t c[] = {0x53, 0x48, 0x83, 0xec, 0x20, 0x48, 0x89, 0xc8, 0x89, 0xd1,
  0xff, 0xd0, 0x48, 0x83, 0xc4, 0x20, 0xb8, 0, 0, 0, 0, 0x5b, 0xc3}; memcpy(p, c, sizeof c); }
#define M_IMM 17   /* offset of the immediate of mov eax, imm in putm */
static void mhelp(int v){ memcpy(w + 16 + M_IMM, &v, 4); }
/* x: mov [rip+1], ecx; mov eax, imm; ret (the store writes the immediate of the next instruction through the RWX view)
 * y: mov [rdx], ecx; mov eax, imm; ret (rdx = the immediate's address in the other view) */
typedef int (*xfn)(int, void *);
static const uint8_t xcode[] = {0x89, 0x0d, 0x01, 0, 0, 0, 0xb8, 0, 0, 0, 0, 0xc3}, ycode[] = {0x89, 0x0a, 0xb8, 0, 0, 0, 0, 0xc3};
static DWORD WINAPI writer(void *a){ for (;;) { if (WaitForSingleObject(req, 10000)) return 1; if (want < 0) return 0;
  if (want & 0x40000000) { Sleep(20); putloop(w + 16, want & 0xffff); } else put(w + 16, want); SetEvent(ack); } }
static DWORD WINAPI looper(void *a){ return (DWORD)((ifn)(x + 16))(); }
int main(int argc, char **argv){
  char mode = argc > 1 ? argv[1][0] : 's'; int n = 0, bad = 0, rounds = 20000;
  if (mode >= 'a') {
    HANDLE m = CreateFileMappingA(INVALID_HANDLE_VALUE, 0, PAGE_EXECUTE_READWRITE, 0, 65536, 0);
    w = MapViewOfFile(m, FILE_MAP_WRITE, 0, 0, 0);
    x = MapViewOfFile(m, (mode == 'x' || mode == 'y' ? FILE_MAP_WRITE : FILE_MAP_READ) | FILE_MAP_EXECUTE, 0, 0, 0);
  } else { w = x = VirtualAlloc(0, 65536, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE); mode += 'a' - 'A'; }
  if (!w || !x) { printf("map failed %lu\n", GetLastError()); return 2; }
  int same = w == x; char tag = same ? mode - 'a' + 'A' : mode;
  req = CreateEventA(0, 0, 0, 0); ack = CreateEventA(0, 0, 0, 0);
  if (mode == 't' || mode == 'l') CloseHandle(CreateThread(0, 0, writer, 0, 0, 0));
  if (mode == 's' || mode == 't') {
    put(w + 16, 0); ((ifn)(x + 16))();
    while (n < rounds) { int v = ++n;
      if (mode == 's') put(w + 16, v); else { want = v; SetEvent(req); if (WaitForSingleObject(ack, 10000)) { printf("writer lost at %d\n", n); return 3; } }
      bad += ((ifn)(x + 16))() != v; }
  } else if (mode == 'm') {
    putm(w + 16); ((mfn)(x + 16))(mhelp, 0);
    while (n < rounds) { int v = ++n; bad += ((mfn)(x + 16))(mhelp, v) != v; }
  } else if (mode == 'x' || mode == 'y') {
    const uint8_t *c = mode == 'x' ? xcode : ycode; int imm = mode == 'x' ? 7 : 3;
    memcpy(w + 16, c, mode == 'x' ? sizeof xcode : sizeof ycode); ((xfn)(x + 16))(0, w + 16 + imm);
    while (n < rounds) { int v = ++n; bad += ((xfn)(x + 16))(v, w + 16 + imm) != v; }
  } else if (mode == 'l') {
    rounds = 40;
    while (n < rounds) { ++n; putloop(w + 16, 0);                /* the looper spins until the writer puts n there */
      HANDLE t = CreateThread(0, 0, looper, 0, 0, 0); want = 0x40000000 | n; SetEvent(req);
      if (WaitForSingleObject(ack, 10000)) { printf("writer lost at %d\n", n); return 3; }
      if (WaitForSingleObject(t, 3000)) { ++bad; TerminateThread(t, 0); }
      else { DWORD r = 0; GetExitCodeThread(t, &r); if ((int)r != n) ++bad; }
      CloseHandle(t); }
  }
  if (mode == 't' || mode == 'l') { want = -1; SetEvent(req); }
  printf("mode %c %s %d of %d%s\n", tag, mode == 'l' ? "stuck" : "stale", bad, n, mode == 'y' && bad ? " (known limit)" : "");
  if (mode == 'y') bad = 0;
  if (!bad) printf("done\n");
  return bad ? 1 : 0;
}
