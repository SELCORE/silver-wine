/* shw1: like shw, but one writable+executable view of a section without a file (no second mapping) */
/* shw [seconds]: x86 code run from a view of a section without a file (a second view can write it), never flushed,
 * the way a protector keeps its code. calls/s of many small functions there against the same code in private memory.
 * Since a6-beta6 FEX checks every block of such a view on every entry until the process calls FlushInstructionCache. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef int (*fn)(int);
static const unsigned char body[] = { 0x89, 0xC8, 0x83, 0xC0, 0x01, 0xC3 };  /* mov eax,ecx; add eax,1; ret */
#define NF 4096
static double rate(unsigned char *base, double sec)
{
    LARGE_INTEGER f, a, b; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&a); long long n = 0; int x = 0;
    do { for (int i = 0; i < NF; i++) x = ((fn)(base + i * 16))(x); n += NF; QueryPerformanceCounter(&b); } while ((b.QuadPart - a.QuadPart) < sec * f.QuadPart);
    return n / ((double)(b.QuadPart - a.QuadPart) / f.QuadPart) + (x & 0);
}
static void fill(unsigned char *p) { for (int i = 0; i < NF; i++) memcpy(p + i * 16, body, sizeof body); }
int main(int c, char **v)
{
    double sec = c > 1 ? atof(v[1]) : 1.5; setvbuf(stdout, 0, _IONBF, 0);
    unsigned char *pv = VirtualAlloc(0, NF * 16, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE); fill(pv); DWORD o; VirtualProtect(pv, NF * 16, PAGE_EXECUTE_READ, &o);
    HANDLE s = CreateFileMappingW(INVALID_HANDLE_VALUE, 0, PAGE_EXECUTE_READWRITE, 0, NF * 16, 0);
    unsigned char *rw = MapViewOfFile(s, FILE_MAP_WRITE | FILE_MAP_EXECUTE, 0, 0, 0), *rx = rw;
    if (!rw || !rx) { puts("FAIL map"); return 1; } fill(rw);
    double a = rate(pv, sec), b = rate(rx, sec);
    printf("private %.0f calls/s | one view of a section, no flush %.0f calls/s | ratio %.2f\n", a, b, a / b);
    FlushInstructionCache(GetCurrentProcess(), rx, 16);
    double d = rate(rx, sec); printf("after one flush %.0f calls/s | ratio %.2f\nok\n", d, a / d); return 0;
}
