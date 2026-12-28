/* Silver Wine test: does XInput stop answering when a program turns it off and on (XInputEnable, as games do when
 * their window loses and gets the focus) while a pad is connected and lies still? xinput's pad thread wakes for the
 * read that XInputEnable(FALSE) cancels. If XInputEnable(TRUE) has started a new one by then, the thread waits for
 * that one with xinput's lock held (own/wine 0021), and the next XInputEnable or XInputSetState hangs until the pad
 * sends something. The calls are made on a second thread, the main thread watches the clock.
 *   x86_64-w64-mingw32-gcc -O1 -municode -o sp-padhold.exe sp-padhold.c
 *   wine sp-padhold.exe [rounds, default 2000] [ms a call may take, default 3000] [xinput dll]
 * Use sp-fakepad.c with one pad that stays connected, on a copy of the Wine folder with a throwaway prefix.
 * Exit code: 0 = every call came back, 1 = a call hung, 2 = no XInput, 3 = no pad (nothing was tested). */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

typedef DWORD (WINAPI *get_state_t)(DWORD, void *);
typedef DWORD (WINAPI *set_state_t)(DWORD, void *);
typedef void (WINAPI *enable_t)(BOOL);

static get_state_t get_state;
static set_state_t set_state;
static enable_t enable;
static int rounds;
static volatile LONG done, step;       /* step: the round times 3, plus the call that is running */

static DWORD WINAPI caller(void *arg)
{
    for (int i = 0; i < rounds; i++)
    {
        WORD motors[2] = {0};
        InterlockedExchange(&step, i * 3);
        enable(FALSE);
        InterlockedIncrement(&step);
        enable(TRUE);
        InterlockedIncrement(&step);
        set_state(0, motors);
        if (i % 8 == 7) Sleep(1);
    }
    InterlockedExchange(&done, 1);
    return 0;
}

int wmain(int argc, WCHAR **argv)
{
    static const char *const calls[] = { "XInputEnable(FALSE)", "XInputEnable(TRUE)", "XInputSetState" };
    DWORD limit = argc > 2 ? _wtoi(argv[2]) : 3000, since, now, longest = 0;
    HMODULE xinput = LoadLibraryW(argc > 3 ? argv[3] : L"xinput1_4.dll");
    BYTE state[64];
    LONG seen = -1;

    setvbuf(stdout, NULL, _IONBF, 0);
    rounds = argc > 1 ? _wtoi(argv[1]) : 2000;
    get_state = (get_state_t)(void *)GetProcAddress(xinput, "XInputGetState");
    set_state = (set_state_t)(void *)GetProcAddress(xinput, "XInputSetState");
    enable = (enable_t)(void *)GetProcAddress(xinput, "XInputEnable");
    if (!get_state || !set_state || !enable)
    {
        printf("no XInput\n");
        return 2;
    }
    for (int i = 0; get_state(0, state); i++)
    {
        if (i == 50)
        {
            printf("NOT TESTED: no pad\n");
            return 3;
        }
        Sleep(100);
    }
    since = GetTickCount();
    CloseHandle(CreateThread(NULL, 0, caller, NULL, 0, NULL));
    while (!done)
    {
        LONG at = step;
        Sleep(10);
        now = GetTickCount();
        if (at != seen)
        {
            seen = at;
            since = now;
        }
        if (now - since > longest) longest = now - since;
        if (now - since > limit)
        {
            printf("FAIL: %s hangs in round %ld, no answer for %lu ms\n", calls[at % 3], at / 3, now - since);
            TerminateProcess(GetCurrentProcess(), 1);
        }
    }
    if (get_state(0, state))
    {
        printf("FAIL: the pad is gone after %d rounds\n", rounds);
        return 1;
    }
    printf("ok: %d rounds, no call took longer than about %lu ms, the pad is still there\n", rounds, longest + 10);
    return 0;
}
