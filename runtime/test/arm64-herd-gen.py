# arm64-herd-gen.py <N> <out.c> [R]: source of a herd test program (FEX code buffer and translation stress): N distinct small functions (several branches each, the body repeated R times,
# default 1, to make more host code per function) and a driver. Each pass starts every thread from x = thread id and
# prints a check value (all threads' results mixed), so a wrong translation or link shows as a different check.
# With a 4th argument 'leaf', every function from f16 on also calls f(i % 16) directly: f0..f15 are translated first, so in
# a large code buffer the late callers sit far from their direct-call targets and need out-of-range links.
# With 'selfwrite', a never-called function p<k> follows every 8th function, and when the 6th argument is 1 a writer thread
# makes .text writable and keeps rewriting (with the same value) the first byte of every p<k>: data that shares its page
# with code. Each such write faults, and FEX turns pages whose writes keep faulting into checked pages. The functions
# are not static there, so the compiler keeps them in source order and the p<k> spread over all pages of .text.
# herd.exe <nfuncs> <threads> <passes>: every thread calls the first nfuncs functions once per pass; prints per pass the
# slowest thread's time and a timestamp (s since start).
# herd.exe <nfuncs> <threads> <passes> <hot> <trickle>: instead, each pass calls the first <hot> functions plus <trickle>
# functions never called before (pass p: hot + p*trickle up to hot + (p+1)*trickle), so new code fills the buffer slowly.
import sys, random
N = int(sys.argv[1]); r = random.Random(7); o = open(sys.argv[2], 'w'); R = int(sys.argv[3]) if len(sys.argv) > 3 else 1; LEAF = len(sys.argv) > 4 and sys.argv[4] == 'leaf'; SW = len(sys.argv) > 4 and sys.argv[4] == 'selfwrite'
o.write('#include <windows.h>\n#include <stdio.h>\n#include <stdint.h>\n#include <stdlib.h>\ntypedef uint64_t (*fn)(uint64_t);\n')
for i in range(N):
    k = [r.getrandbits(32) | 1 for _ in range(6)]; s = r.randrange(3, 60)
    body = ''.join('x=x*%du+%du;if(x&%du)x^=%du;else x+=%du;x=(x<<%d)|(x>>%d);if(x&2)x-=%du;' % (k[0], k[1] + j, 1 << ((i + j) % 7), k[2], k[3], s, 64 - s, k[4]) for j in range(R))
    call = ('x=f%d(x);' % (i % 16)) if LEAF and i >= 16 else ''
    st = '' if SW else 'static '
    o.write('__attribute__((noinline)) %suint64_t f%d(uint64_t x){%s%sreturn x^%du;}\n' % (st, i, body, call, k[5]))
    if SW and i % 8 == 7:
        o.write('__attribute__((noinline,used)) uint64_t p%d(uint64_t x){return x*%du+%du;}\n' % (i // 8, k[0], k[1]))
o.write('static fn T[%d]={' % N + ','.join('f%d' % i for i in range(N)) + '};\n')
if SW:
    o.write('#define SELFWRITE 1\nstatic void *PD[%d]={' % (N // 8) + ','.join('(void*)p%d' % i for i in range(N // 8)) + '};\n')
    o.write(r'''
static volatile LONG Stop;
// One pad per 4 KiB page, rewritten with its own value as fast as the faults allow: data that shares its page with code.
static DWORD WINAPI writer(LPVOID a){ int n = sizeof PD / sizeof *PD; uintptr_t lo = (uintptr_t)PD[0], hi = lo; DWORD old;
  for (int i = 0; i < n; i++) { uintptr_t q = (uintptr_t)PD[i]; if (q < lo) lo = q; if (q > hi) hi = q; }
  lo &= ~(uintptr_t)4095; if (!VirtualProtect((void*)lo, hi + 64 - lo, PAGE_EXECUTE_READWRITE, &old)) { printf("writer: VirtualProtect failed %lu\n", GetLastError()); return 1; }
  volatile uint8_t **pg = calloc(n, sizeof *pg); int m = 0; uintptr_t last = 0;
  for (int i = 0; i < n; i++) { uintptr_t q = (uintptr_t)PD[i] & ~(uintptr_t)4095; if (q != last) { pg[m++] = (volatile uint8_t*)PD[i]; last = q; } }
  if ((int)(intptr_t)a == 2) m = 1; // mode 2: one slot of one page only
  printf("writer: %d pages\n", m); fflush(stdout); uint64_t w = 0;
  while (!Stop) for (int i = 0; i < m; i++) { pg[i][0] = pg[i][0]; ++w; }
  printf("writer: %llu writes\n", (unsigned long long)w); return 0; }
''')

o.write(r'''
static int NF, NT, NP, NH, ND; static volatile LONG Go; static double *Tm; static LARGE_INTEGER Fq, T0;
static HANDLE *Ev, *Dn; static volatile uint64_t Sink; static uint64_t *Res;
static double now(void){ LARGE_INTEGER c; QueryPerformanceCounter(&c); return (double)(c.QuadPart - T0.QuadPart) / Fq.QuadPart; }
static DWORD WINAPI th(LPVOID a){ int id = (int)(intptr_t)a; uint64_t x = id;
  for (int p = 0; p < NP; p++) { WaitForSingleObject(Ev[id], INFINITE); double t = now(); x = id;
    if (NH) { for (int i = 0; i < NH; i++) x = T[i](x); int b = NH + p * ND, e = b + ND; if (e > NF) e = NF; for (int i = b; i < e; i++) x = T[i](x); }
    else for (int i = 0; i < NF; i++) x = T[i](x);
    Tm[id] = now() - t; Res[id] = x; SetEvent(Dn[id]); }
  Sink += x; return 0; }
int main(int c, char **v){ NF = atoi(v[1]); NT = atoi(v[2]); NP = atoi(v[3]); if (c > 5) { NH = atoi(v[4]); ND = atoi(v[5]); } if (NF > (int)(sizeof T / sizeof *T)) NF = sizeof T / sizeof *T;
  QueryPerformanceFrequency(&Fq); QueryPerformanceCounter(&T0);
  Tm = calloc(NT, sizeof *Tm); Res = calloc(NT, sizeof *Res); Ev = calloc(NT, sizeof *Ev); Dn = calloc(NT, sizeof *Dn);
  for (int i = 0; i < NT; i++) { Ev[i] = CreateEventA(0, 0, 0, 0); Dn[i] = CreateEventA(0, 0, 0, 0); CreateThread(0, 0, th, (LPVOID)(intptr_t)i, 0, 0); }
  printf("herd: funcs %d threads %d passes %d hot %d trickle %d\n", NF, NT, NP, NH, ND); fflush(stdout);
#ifdef SELFWRITE
  HANDLE Wt = 0; if (c > 6 && atoi(v[6])) Wt = CreateThread(0, 0, writer, (LPVOID)(intptr_t)atoi(v[6]), 0, 0);
#endif
  for (int p = 0; p < NP; p++) { double t = now();
    for (int i = 0; i < NT; i++) SetEvent(Ev[i]);
    WaitForMultipleObjects(NT, Dn, TRUE, INFINITE);
    double mx = 0, sum = 0; for (int i = 0; i < NT; i++) { if (Tm[i] > mx) mx = Tm[i]; sum += Tm[i]; }
    uint64_t ck = 0; for (int i = 0; i < NT; i++) ck = ck * 1000003u ^ Res[i];
    printf("pass %d at %.1f s: wall %.3f s, slowest thread %.3f s, mean %.3f s, check %016llx\n", p + 1, t, now() - t, mx, sum / NT, (unsigned long long)ck); fflush(stdout); }
#ifdef SELFWRITE
  Stop = 1; if (Wt) WaitForSingleObject(Wt, 5000);
#endif
  return 0; }
''')
