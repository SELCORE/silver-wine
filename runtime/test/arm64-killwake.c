/* arm64-killwake: threads waiting on a condition variable (critical section and SRW lock) or in WaitOnAddress are
 * killed after 0-2 ms, 200 times, while another thread keeps waking those queues. A kill that left an ntdll
 * wait-on-address queue lock taken stops the waker: FAIL. Build it for i686 (the 32-bit case, fex 0009) and x86_64.
 * i686-w64-mingw32-clang -O2 -o arm64-killwake-i686.exe arm64-killwake.c -lsynchronization */
#include <windows.h>
#include <stdio.h>
static CRITICAL_SECTION cs;
static SRWLOCK srw = SRWLOCK_INIT;
static CONDITION_VARIABLE cv = CONDITION_VARIABLE_INIT;
static volatile LONG addr, wakes, started, stop;
static DWORD WINAPI waker(void *a)
{
    while (!stop) { WakeByAddressAll((void *)&addr); WakeAllConditionVariable(&cv); WakeConditionVariable(&cv); InterlockedIncrement(&wakes); }
    return 0;
}
static DWORD WINAPI waiter(void *a)
{
    int k = (int)(ULONG_PTR)a % 3; LONG v = 0;
    InterlockedIncrement(&started);
    if (k == 0) { EnterCriticalSection(&cs); for (;;) SleepConditionVariableCS(&cv, &cs, INFINITE); }
    if (k == 1) { AcquireSRWLockShared(&srw); for (;;) SleepConditionVariableSRW(&cv, &srw, INFINITE, CONDITION_VARIABLE_LOCKMODE_SHARED); }
    for (;;) WaitOnAddress(&addr, &v, 4, INFINITE);
}
int main(void)
{
    HANDLE wk;
    InitializeCriticalSection(&cs);
    wk = CreateThread(0, 0, waker, 0, 0, 0);
    for (int r = 0; r < 200; r++)
    {
        LONG s = started, w; HANDLE t = CreateThread(0, 0, waiter, (void *)(ULONG_PTR)r, 0, 0); int q;
        for (q = 0; started == s && q < 5000; q++) Sleep(q > 20);
        Sleep(r % 3);
        TerminateThread(t, 3);
        if (WaitForSingleObject(t, 5000)) { printf("FAIL killed waiter %d still there\n", r); ExitProcess(1); }
        CloseHandle(t);
        w = wakes;
        for (q = 0; wakes == w && q < 200; q++) Sleep(10);
        if (wakes == w) { printf("FAIL waker stopped after killing kind %d (round %d)\n", r % 3, r); fflush(stdout); ExitProcess(1); }
        if (r % 3 == 0) { if (!TryEnterCriticalSection(&cs)) Sleep(1); else LeaveCriticalSection(&cs); }
    }
    stop = 1; WaitForSingleObject(wk, 5000);
    puts("ok");
    ExitProcess(0);
}
