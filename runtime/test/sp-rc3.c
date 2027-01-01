/* checks for the wine 12.0-rc3 fixes this wine takes (patches/arm64/upstream/wine 0016 to 0027).
 * usage: sp-rc3.exe   -> one line per check, exit code = number of wrong ones */
#include <windows.h>
#include <wininet.h>
#include <stdio.h>
#include <string.h>

static int wrong;
static void check(const char *name, int ok, const char *what) { printf("%-5s %s: %s\n", ok ? "ok" : "WRONG", name, what); fflush(stdout); wrong += !ok; }

#ifdef __x86_64__
typedef EXCEPTION_DISPOSITION (WINAPI *handler_t)(EXCEPTION_RECORD *, void *, CONTEXT *, DISPATCHER_CONTEXT *);
static int finals;
static void WINAPI final(ULONG flags, ULONG64 frame) { finals++; }

/* a jump out to an __except whose block shares its range with an outer __finally: that one must not run */
static void c_handler(const char *dll)
{
    static ULONG table[1 + 2 * 4];
    handler_t h = (handler_t)GetProcAddress(LoadLibraryA(dll), "__C_specific_handler");
    ULONG64 base = (ULONG_PTR)GetModuleHandleA(NULL);
    EXCEPTION_RECORD rec = {.ExceptionFlags = 2 /* unwinding */};
    DISPATCHER_CONTEXT d = {0};
    static CONTEXT ctx;
    char s[64], name[64];
    if (!h) { printf("skip  %s has no __C_specific_handler\n", dll); return; }
    table[0] = 2;
    ULONG r[8] = {0x200, 0x400, (ULONG)((ULONG64)final - base), 0x200, 0x200, 0x400, (ULONG)((ULONG64)final - base), 0};
    memcpy(table + 1, r, sizeof(r));
    d.ImageBase = base; d.ControlPc = base + 0x202; d.TargetIp = base + 0x200; d.HandlerData = table; d.ContextRecord = &ctx;
    finals = 0; h(&rec, (void *)0x1234, &ctx, &d);
    sprintf(name, "except target, %s", dll); sprintf(s, "the outer __finally ran %d times, 0 is right", finals);
    check(name, finals == 0, s);
    /* the control: another target, so the __finally belongs to it */
    d.ScopeIndex = 0; table[4] = 0x201; finals = 0; h(&rec, (void *)0x1234, &ctx, &d);
    sprintf(name, "except control, %s", dll); sprintf(s, "the __finally ran %d times, 1 is right", finals);
    check(name, finals == 1, s);
}
#endif

static void input_idle(void)
{
    STARTUPINFOA si = {sizeof(si)}; PROCESS_INFORMATION pi; char me[MAX_PATH], cmd[MAX_PATH + 16], s[80]; DWORD a, b; int i;
    GetModuleFileNameA(NULL, me, sizeof(me)); sprintf(cmd, "\"%s\" window", me);
    if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) { check("input idle", 0, "no child"); return; }
    WaitForInputIdle(pi.hProcess, 5000);
    GetProcessHandleCount(GetCurrentProcess(), &a);
    for (i = 0; i < 50; i++) WaitForInputIdle(pi.hProcess, 100);
    GetProcessHandleCount(GetCurrentProcess(), &b);
    TerminateProcess(pi.hProcess, 0); WaitForSingleObject(pi.hProcess, 5000); CloseHandle(pi.hProcess); CloseHandle(pi.hThread);
    sprintf(s, "%ld handles more after 50 calls", (long)(b - a)); check("input idle", (long)(b - a) < 5, s);
}

static void long_timeout(void)
{
    /* longer than the time that is left until the clock's end */
    HANDLE t = CreateWaitableTimerA(NULL, TRUE, NULL); LARGE_INTEGER due; DWORD r; char s[80];
    due.QuadPart = -0x7fffffffffffff00ll;
    SetWaitableTimer(t, &due, 0, NULL, NULL, FALSE);
    r = WaitForSingleObject(t, 300); sprintf(s, "the wait gave %lu, 258 (not yet) is right", r); check("very long timer", r == WAIT_TIMEOUT, s);
    due.QuadPart = -1000000; SetWaitableTimer(t, &due, 0, NULL, NULL, FALSE);
    r = WaitForSingleObject(t, 3000); sprintf(s, "the wait gave %lu, 0 is right", r); check("short timer control", r == 0, s);
    CloseHandle(t);
}

static void connected(void)
{
    WCHAR name[64]; DWORD flags = 0; BOOL r; DWORD e; char s[80];
    SetLastError(0xdead); r = InternetGetConnectedStateExW(&flags, name, 64, 0); e = GetLastError();
    sprintf(s, "returned %d, last error %#lx, 0 is right", r, e); check("connected state", e == 0, s);
}

static void char_prev(void)
{
    /* two korean characters in code page 949, both bytes of the first are lead bytes too, then a letter */
    static const char t[] = "\xb0\xa1\xb0\xa2" "b"; char s[80]; int a = CharPrevExA(949, t, t + 4, 0) - t, b = CharPrevExA(949, "a\xb0\xa1", "a\xb0\xa1" + 1, 0) != NULL;
    static const char u[] = "\xb0\xa1" "bc"; int c = CharPrevExA(949, u, u + 3, 0) - u;
    sprintf(s, "from 4 to %d (2 is right), from 3 to %d (2 is right)", a, c); check("korean CharPrev", a == 2 && c == 2 && b, s);
    static const char v[] = "\xb0\xa1" "b"; int d = CharPrevExA(949, v, v + 2, 0) - v; sprintf(s, "from 2 to %d (0 is right)", d); check("korean CharPrev, one character", d == 0, s);
}

int main(int argc, char **argv)
{
    if (argc > 1) { MSG m; CreateWindowA("static", "x", 0, 0, 0, 1, 1, HWND_MESSAGE, 0, 0, 0); while (GetMessageA(&m, 0, 0, 0)) DispatchMessageA(&m); return 0; }
#ifdef __x86_64__
    c_handler("ntdll.dll"); c_handler("msvcrt.dll"); c_handler("ucrtbase.dll");
#endif
    input_idle(); long_timeout(); connected(); char_prev();
    printf("%d wrong\n", wrong);
    return wrong;
}
