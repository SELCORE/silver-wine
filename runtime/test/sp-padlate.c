/* Silver Wine test: finds a controller the way Unreal Engine does. It asks XInput for all four pads
 * at the start and then only once after each WM_DEVICECHANGE, on its next frame. Made for
 * silver_pad_notify in runtime/build-wine.sh (issue #21): without it a pad connected while this
 * program runs is missed.
 *   x86_64-w64-mingw32-gcc -O1 -municode -o sp-padlate.exe sp-padlate.c -luser32
 *   wine sp-padlate.exe [seconds] [pads expected at the end, default 1] [xinput dll]
 * For silver_bus_unlink connect four pads before the start, take all of them away at once and connect one a
 * second later, with 1 expected at the end: without the edit that pad never shows up (exit code 3).
 * Connect a pad (or use sp-fakepad.c) after the line "ready". Prints each device message, each look
 * that changed something, and at the end the pads found by looking and the pads that are really there.
 * Exit code: 0 = all found, 1 = a pad was missed, 3 = Wine itself does not have the expected number
 * (nothing was tested). */
#include <windows.h>
#include <dbt.h>
#include <stdio.h>
#include <stdlib.h>

typedef DWORD (WINAPI *get_state_t)(DWORD, void *);

static BOOL look;
static int messages;
static DWORD start;

static LRESULT CALLBACK proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == WM_DEVICECHANGE)
    {
        printf("%6lu ms message %04x\n", GetTickCount() - start, (UINT)wp);
        messages++;
        look = TRUE;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static int pads(get_state_t get_state)
{
    BYTE state[64];
    int i, mask = 0;
    for (i = 0; i < 4; i++) if (!get_state(i, state)) mask |= 1 << i;
    return mask;
}

int wmain(int argc, WCHAR **argv)
{
    DWORD seconds = argc > 1 ? _wtoi(argv[1]) : 10;
    int expected = argc > 2 ? _wtoi(argv[2]) : 1;
    const WCHAR *dll = argc > 3 ? argv[3] : L"xinput1_4.dll";
    WNDCLASSW cls = { .lpfnWndProc = proc, .lpszClassName = L"sp_padlate", .hInstance = GetModuleHandleW(NULL) };
    get_state_t get_state = (get_state_t)(void *)GetProcAddress(LoadLibraryW(dll), "XInputGetState");
    int seen, now, there;
    MSG msg;

    setvbuf(stdout, NULL, _IONBF, 0);
    RegisterClassW(&cls);
    if (!get_state || !CreateWindowW(cls.lpszClassName, L"", WS_OVERLAPPEDWINDOW, 0, 0, 100, 100, 0, 0, cls.hInstance, 0))
    {
        printf("no XInput or no window\n");
        return 2;
    }
    start = GetTickCount();
    seen = pads(get_state);
    printf("ready, pads %x\n", seen);
    while (GetTickCount() - start < seconds * 1000)
    {
        while (PeekMessageW(&msg, 0, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
        if (look)
        {
            look = FALSE;
            now = pads(get_state);
            if (now != seen) printf("%6lu ms pads %x\n", GetTickCount() - start, now);
            seen = now;
        }
        Sleep(8);
    }
    there = pads(get_state);
    now = __builtin_popcount(there) != expected ? 3 : seen != there;
    printf("%s: found %x, there %x, %d messages\n", now == 3 ? "NOT TESTED" : now ? "MISSED" : "ok", seen, there, messages);
    return now;
}
