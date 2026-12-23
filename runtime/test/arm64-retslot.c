/* arm64-retslot: an x86 stub "call [rip+slot]; ret" calls a native (ARM64EC) function with the stack 16-byte aligned at
 * the call, which is off by 8 from the x64 ABI: FEX then returns through an x86 RET of its own (X64ReturnInstr). With
 * that RET at a 64 KiB-aligned address it shared a lookup-cache L1 entry with a stub at an 8 KiB-aligned address, and
 * every call took a full lookup. Runs the stub at an 8 KiB-aligned address and 16 bytes past one, and fails if the
 * aligned one is more than 2x slower.
 * x86_64-w64-mingw32-clang -O2 -o arm64-retslot.exe arm64-retslot.c */
#include <windows.h>
#include <stdio.h>
#include <string.h>
typedef DWORD (*fn_t)(void);
static volatile DWORD sink;
static double run(fn_t f, long n)
{
    LARGE_INTEGER q, a, b; long i;
    QueryPerformanceFrequency(&q);
    for (i = 0; i < 100000; i++) sink += f();
    QueryPerformanceCounter(&a);
    for (i = 0; i < n; i++) sink += f();
    QueryPerformanceCounter(&b);
    return 1e9 * (b.QuadPart - a.QuadPart) / q.QuadPart / n;
}
int main(void)
{
    void *target = (void *)GetProcAddress(GetModuleHandleA("kernel32.dll"), "GetLastError");
    unsigned char *base = VirtualAlloc(NULL, 0x10000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    size_t offs[2] = { 0x2000, 0x2010 };
    double t[2];
    DWORD old;
    int k;
    if (!base || !target) { puts("FAIL setup"); return 1; }
    for (k = 0; k < 2; k++)
    {
        unsigned char *m = base + offs[k];
        m[0] = 0xff; m[1] = 0x15; *(int *)(m + 2) = 0x100 - 6; m[6] = 0xc3;   /* call [rip+0xfa]; ret */
        memcpy(m + 0x100, &target, 8);
    }
    VirtualProtect(base, 0x10000, PAGE_EXECUTE_READ, &old);
    FlushInstructionCache(GetCurrentProcess(), base, 0x10000);
    for (k = 0; k < 2; k++) t[k] = run((fn_t)(base + offs[k]), 2000000);
    for (k = 0; k < 2; k++) t[k] = t[k] < run((fn_t)(base + offs[k]), 2000000) ? t[k] : run((fn_t)(base + offs[k]), 2000000);
    printf("stub at 8 KiB-aligned %.1f ns, 16 bytes past %.1f ns a call\n", t[0], t[1]);
    if (t[0] > 2 * t[1]) { printf("FAIL aligned stub %.1fx slower\n", t[0] / t[1]); return 1; }
    puts("ok");
    return 0;
}
