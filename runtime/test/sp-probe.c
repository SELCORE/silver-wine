/* Silver Wine test: prints what Windows programs are told about the screen: system DPI, screen and
 * virtual screen size, the current and the registry display mode, the monitors, the cursor clip
 * rectangle, the cursor position and the list of display modes. It opens no window and changes
 * nothing.
 *   x86_64-w64-mingw32-gcc -O1 -o sp-probe.exe sp-probe.c
 *   wine sp-probe.exe */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <stdio.h>
#include <string.h>

static BOOL CALLBACK mon_cb(HMONITOR m, HDC dc, LPRECT r, LPARAM p)
{
    MONITORINFOEXW mi;
    (void)dc; (void)r; (void)p;
    mi.cbSize = sizeof(mi);
    if (GetMonitorInfoW(m, (MONITORINFO *)&mi))
        printf("monitor %ls%s: %ld,%ld-%ld,%ld work %ld,%ld-%ld,%ld\n", mi.szDevice,
               (mi.dwFlags & MONITORINFOF_PRIMARY) ? " (primary)" : "",
               mi.rcMonitor.left, mi.rcMonitor.top, mi.rcMonitor.right, mi.rcMonitor.bottom,
               mi.rcWork.left, mi.rcWork.top, mi.rcWork.right, mi.rcWork.bottom);
    return TRUE;
}

int main(void)
{
    DEVMODEW dm; RECT clip; POINT pt; DWORD i;

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);   /* as the game is */
    printf("system dpi: %u\n", GetDpiForSystem());
    printf("screen: %d x %d\n", GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN));
    printf("virtual screen: %d,%d %d x %d, monitors %d\n",
           GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN),
           GetSystemMetrics(SM_CXVIRTUALSCREEN), GetSystemMetrics(SM_CYVIRTUALSCREEN), GetSystemMetrics(SM_CMONITORS));
    memset(&dm, 0, sizeof(dm)); dm.dmSize = sizeof(dm);
    if (EnumDisplaySettingsW(NULL, ENUM_CURRENT_SETTINGS, &dm))
        printf("current mode: %lu x %lu @ %lu Hz, %lu bpp\n", dm.dmPelsWidth, dm.dmPelsHeight, dm.dmDisplayFrequency, dm.dmBitsPerPel);
    memset(&dm, 0, sizeof(dm)); dm.dmSize = sizeof(dm);
    if (EnumDisplaySettingsW(NULL, ENUM_REGISTRY_SETTINGS, &dm))
        printf("registry mode: %lu x %lu @ %lu Hz\n", dm.dmPelsWidth, dm.dmPelsHeight, dm.dmDisplayFrequency);
    EnumDisplayMonitors(NULL, NULL, mon_cb, 0);
    if (GetClipCursor(&clip)) printf("clip: %ld,%ld-%ld,%ld\n", clip.left, clip.top, clip.right, clip.bottom);
    if (GetCursorPos(&pt)) printf("cursor: %ld,%ld\n", pt.x, pt.y);
    for (i = 0; ; i++)
    {
        memset(&dm, 0, sizeof(dm)); dm.dmSize = sizeof(dm);
        if (!EnumDisplaySettingsW(NULL, i, &dm)) break;
        if (dm.dmBitsPerPel == 32) printf("mode: %lu x %lu @ %lu Hz\n", dm.dmPelsWidth, dm.dmPelsHeight, dm.dmDisplayFrequency);
    }
    return 0;
}
