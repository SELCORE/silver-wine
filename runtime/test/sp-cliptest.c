/* Silver Wine test: behaves like a game that keeps the mouse in its full-screen window. Made for the
 * Retina and refresh rate fix (silver_retina_refresh in runtime/build-wine.sh): run it in a prefix with
 * RetinaMode=y and change the display's refresh rate meanwhile (sp-display toggle). Before the fix
 * Wine then takes the screen for half its size and clips the cursor of a full-screen window to that,
 * which this process, still in Retina mode, halves again: the pointer is pulled into the top left
 * quarter of the screen (sp-display shows where it really is). After the fix only the rate changes.
 *   x86_64-w64-mingw32-gcc -O1 -o sp-cliptest.exe sp-cliptest.c -lgdi32
 * Usage: wine sp-cliptest.exe [seconds] [follow]
 *   Makes a borderless window over the primary monitor. While it is the foreground window it calls
 *   ClipCursor(window) five times a second, and once a second it activates the window again (that is
 *   where Wine sets its own clip for a full-screen window, as it does on a click in the window) and
 *   tries to put the cursor near the window's bottom right corner. It prints a line, starting with
 *   the local time as sp-display's lines do, whenever what Windows reports changes: screen size,
 *   display mode, window, clip rectangle, where the cursor ended up. It ends after [seconds]
 *   (default 40) or when the window is closed.
 *   follow: resize the window to the primary monitor when that changes. */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void say(const char *fmt, ...)
{
    SYSTEMTIME t; va_list ap;
    GetLocalTime(&t);
    printf("%02d:%02d:%02d.%03d  ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
    va_start(ap, fmt); vprintf(fmt, ap); va_end(ap);
    printf("\n"); fflush(stdout);
}

static LRESULT CALLBACK wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == WM_DISPLAYCHANGE) say("WM_DISPLAYCHANGE %d x %d, %d bpp", LOWORD(lp), HIWORD(lp), (int)wp);
    if (msg == WM_DESTROY) PostQuitMessage(0);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static RECT primary_rect(void)
{
    MONITORINFO mi; POINT zero = {0, 0};
    mi.cbSize = sizeof(mi);
    GetMonitorInfoW(MonitorFromPoint(zero, MONITOR_DEFAULTTOPRIMARY), &mi);
    return mi.rcMonitor;
}

struct state { int sw, sh; DWORD mw, mh, hz; RECT mon, win, clip; POINT cur; int fg; };

int main(int argc, char **argv)
{
    int secs = argc > 1 ? atoi(argv[1]) : 40, follow = argc > 2 && !strcmp(argv[2], "follow");
    int quit = 0, clipping = 0;
    WNDCLASSW wc; HWND hwnd; MSG msg; RECT r; DEVMODEW dm;
    struct state old, now; DWORD start = GetTickCount(), tick = 0, last_second = 0;

    if (secs <= 0) secs = 40;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);   /* as the game is */
    memset(&wc, 0, sizeof(wc));
    wc.lpfnWndProc = wndproc; wc.hInstance = GetModuleHandleW(NULL); wc.lpszClassName = L"SilverClipTest";
    wc.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    wc.hbrBackground = (HBRUSH)GetStockObject(DKGRAY_BRUSH);
    RegisterClassW(&wc);
    r = primary_rect();
    hwnd = CreateWindowExW(0, wc.lpszClassName, L"Silver Wine clip test", WS_POPUP | WS_VISIBLE,
                           r.left, r.top, r.right - r.left, r.bottom - r.top, NULL, NULL, wc.hInstance, NULL);
    if (!hwnd) { say("CreateWindow failed %lu", GetLastError()); return 1; }
    SetForegroundWindow(hwnd);
    memset(&old, 0xff, sizeof(old));
    while (GetTickCount() - start < (DWORD)secs * 1000)
    {
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE))
        {
            if (msg.message == WM_QUIT) quit = 1;
            TranslateMessage(&msg); DispatchMessageW(&msg);
        }
        if (quit) break;
        if (GetTickCount() - tick >= 200)
        {
            tick = GetTickCount();
            memset(&now, 0, sizeof(now));
            now.sw = GetSystemMetrics(SM_CXSCREEN); now.sh = GetSystemMetrics(SM_CYSCREEN);
            memset(&dm, 0, sizeof(dm)); dm.dmSize = sizeof(dm);
            if (EnumDisplaySettingsW(NULL, ENUM_CURRENT_SETTINGS, &dm)) { now.mw = dm.dmPelsWidth; now.mh = dm.dmPelsHeight; now.hz = dm.dmDisplayFrequency; }
            now.mon = primary_rect();
            if (follow && !EqualRect(&now.mon, &old.mon))
                SetWindowPos(hwnd, NULL, now.mon.left, now.mon.top, now.mon.right - now.mon.left, now.mon.bottom - now.mon.top, SWP_NOZORDER | SWP_NOACTIVATE);
            GetWindowRect(hwnd, &now.win);
            now.fg = GetForegroundWindow() == hwnd;
            if (now.fg)
            {
                ClipCursor(&now.win);           /* what a game does to keep the mouse in its window */
                clipping = 1;
                if (GetTickCount() - last_second >= 1000)
                {
                    last_second = GetTickCount();
                    SetActiveWindow(hwnd);      /* Wine clips for a full-screen window here, as on a click */
                    SetCursorPos(now.win.right - 20, now.win.bottom - 20);
                }
            }
            else if (clipping)                  /* another window came to the front: let the mouse go */
            {
                ClipCursor(NULL);
                clipping = 0;
            }
            GetClipCursor(&now.clip);
            GetCursorPos(&now.cur);
            if (memcmp(&now, &old, sizeof(now)))
            {
                say("screen %d x %d | mode %lu x %lu @ %lu Hz | monitor %ld,%ld-%ld,%ld | window %ld,%ld-%ld,%ld | clip %ld,%ld-%ld,%ld | cursor %ld,%ld | %s",
                    now.sw, now.sh, now.mw, now.mh, now.hz,
                    now.mon.left, now.mon.top, now.mon.right, now.mon.bottom,
                    now.win.left, now.win.top, now.win.right, now.win.bottom,
                    now.clip.left, now.clip.top, now.clip.right, now.clip.bottom,
                    now.cur.x, now.cur.y, now.fg ? "foreground" : "not foreground");
                old = now;
            }
        }
        Sleep(10);
    }
    ClipCursor(NULL);
    say("done");
    return 0;
}
