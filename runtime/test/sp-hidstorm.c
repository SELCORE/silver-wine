/* Silver Wine test: many programs' worth of controller reads while the controllers come and go. Each thread finds
 * the HID and xinput devices, opens them, starts reads, asks for strings, reports and features, writes, cancels or not, and
 * closes, all in random order, with sp-fakepad.c (SP_FAKEPAD_MOVE=1) replugging the pads fast. It looks for memory used after it was
 * freed in the driver host (winedevice.exe): set GlobalFlag=0x20 (REG_DWORD) under
 * HKLM\Software\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\winedevice.exe in the throwaway
 * prefix, so that freed memory is filled and a stale pointer crashes at once.
 *   x86_64-w64-mingw32-gcc -O1 -municode -o sp-hidstorm.exe sp-hidstorm.c -lsetupapi -lhid
 *   wine sp-hidstorm.exe <ms> [threads, default 6]
 * Prints "ready", then "ok: ..." with the counts and the longest single step. A step that takes over 10 s prints
 * "stuck <what>" and the exit code is 3. Whether the driver host lived is in the Wine log ("Unhandled"), and in
 * "seconds with a device": it stays far below the length of the run once the host is gone. */
#include <windows.h>
#include <setupapi.h>
#include <hidsdi.h>
#include <stdio.h>
static const GUID guid_xinput = {0x6c53d5fd, 0x6480, 0x440f, {0xb6, 0x18, 0x47, 0x67, 0x50, 0xc5, 0xe1, 0xa6}};
#define MAXT 32
static struct state { const char *what; DWORD since; } state[MAXT];
static volatile LONG stop, opens, reads, done, ioctls, lists; static LONG sec_seen[4096]; static DWORD t0;
static void step(int n, const char *what) { state[n].since = GetTickCount(); state[n].what = what; }
static HANDLE open_one(const GUID *guid, unsigned pick)
{
    char buf[1024]; SP_DEVICE_INTERFACE_DETAIL_DATA_W *d = (void *)buf; SP_DEVICE_INTERFACE_DATA iface = {sizeof(iface)};
    HDEVINFO set = SetupDiGetClassDevsW(guid, NULL, NULL, DIGCF_DEVICEINTERFACE | DIGCF_PRESENT);
    HANDLE h = INVALID_HANDLE_VALUE; DWORD i, n = 0;
    if (set == INVALID_HANDLE_VALUE) return h;
    while (SetupDiEnumDeviceInterfaces(set, NULL, guid, n, &iface)) n++;
    InterlockedIncrement(&lists);
    if (n)
    {
        i = pick % n; d->cbSize = sizeof(*d);
        if (SetupDiEnumDeviceInterfaces(set, NULL, guid, i, &iface) &&
            SetupDiGetDeviceInterfaceDetailW(set, &iface, d, sizeof(buf), NULL, NULL))
            h = CreateFileW(d->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                            OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL);
    }
    SetupDiDestroyDeviceInfoList(set);
    return h;
}
static DWORD WINAPI storm(void *arg)
{
    int n = (int)(INT_PTR)arg, i, k; unsigned r = 12345 + n * 7919;
    BYTE buf[4][256], rep[256]; OVERLAPPED ov[4]; BOOL used[4]; HANDLE ev[4]; WCHAR str[128]; DWORD got;
    for (i = 0; i < 4; i++) ev[i] = CreateEventW(NULL, TRUE, FALSE, NULL);
    while (!stop)
    {
        GUID hid; HANDLE h; PHIDP_PREPARSED_DATA pp = NULL;
        HidD_GetHidGuid(&hid);
#define R(m) ((r = r * 1103515245 + 12345) >> 16) % (m)
        step(n, "open"); k = R(3); i = R(8); h = open_one(k ? &guid_xinput : &hid, i);
        if (h == INVALID_HANDLE_VALUE) { step(n, "sleep"); Sleep(R(4)); continue; }
        InterlockedIncrement(&opens); sec_seen[((GetTickCount() - t0) / 1000) % 4096] = 1; memset(used, 0, sizeof(used));
        for (k = R(12) + 1; k > 0 && !stop; k--) switch (R(12))
        {
        case 0: case 1: case 2:
            i = R(4); if (used[i]) break;
            step(n, "read"); memset(&ov[i], 0, sizeof(ov[i])); ov[i].hEvent = ev[i]; ResetEvent(ev[i]);
            if (ReadFile(h, buf[i], sizeof(buf[i]), NULL, &ov[i]) || GetLastError() == ERROR_IO_PENDING) used[i] = TRUE;
            InterlockedIncrement(&reads); break;
        case 3: step(n, "preparsed"); if (HidD_GetPreparsedData(h, &pp)) { HidD_FreePreparsedData(pp); pp = NULL; } InterlockedIncrement(&ioctls); break;
        case 4: step(n, "feature"); memset(rep, 0, sizeof(rep)); HidD_GetFeature(h, rep, 64); InterlockedIncrement(&ioctls); break;
        case 5: step(n, "input"); memset(rep, 0, sizeof(rep)); HidD_GetInputReport(h, rep, 64); InterlockedIncrement(&ioctls); break;
        case 6: step(n, "string"); HidD_GetProductString(h, str, sizeof(str)); InterlockedIncrement(&ioctls); break;
        case 7: step(n, "buffers"); HidD_SetNumInputBuffers(h, 2 + R(60)); InterlockedIncrement(&ioctls); break;
        case 8: step(n, "output"); memset(rep, 0, sizeof(rep)); HidD_SetOutputReport(h, rep, 5 + R(20)); InterlockedIncrement(&ioctls); break;
        case 9: case 10:
            step(n, "write"); { OVERLAPPED w; memset(&w, 0, sizeof(w)); memset(rep, 0, sizeof(rep));
            if (WriteFile(h, rep, 5 + R(20), NULL, &w) || GetLastError() == ERROR_IO_PENDING) GetOverlappedResult(h, &w, &got, TRUE); }
            InterlockedIncrement(&ioctls); break;
        case 11: step(n, "cancel"); CancelIoEx(h, R(2) ? NULL : &ov[R(4)]); if (R(2)) Sleep(R(8)); break;
        }
        if (R(3)) { step(n, "cancel"); CancelIoEx(h, NULL); }   /* else the close ends the reads */
        if (R(2)) { step(n, "close"); CloseHandle(h); h = NULL; }
        for (i = 0; i < 4; i++) if (used[i])
        {
            step(n, "wait");
            if (h) { CancelIoEx(h, &ov[i]); if (GetOverlappedResult(h, &ov[i], &got, TRUE)) InterlockedIncrement(&done); }
            else WaitForSingleObject(ev[i], 2000);  /* the event is set once the closed read is over */
        }
        if (h) { step(n, "close"); CloseHandle(h); }
    }
    step(n, NULL); return 0;
}
int wmain(int argc, WCHAR **argv)
{
    DWORD ms = argc > 1 ? _wtoi(argv[1]) : 30000, longest = 0, secs = 0, i, now; int n = argc > 2 ? _wtoi(argv[2]) : 6, stuck = 0;
    if (n < 1 || n > MAXT) return 2;
    setvbuf(stdout, NULL, _IONBF, 0); t0 = GetTickCount(); printf("ready\n");
    for (i = 0; i < (DWORD)n; i++) CloseHandle(CreateThread(NULL, 0, storm, (void *)(INT_PTR)i, 0, NULL));
    while ((now = GetTickCount()) - t0 < ms + 15000)
    {
        int busy = 0;
        if (now - t0 >= ms) stop = 1;
        for (i = 0; i < (DWORD)n; i++)
        {
            const char *w = state[i].what; DWORD d = now - state[i].since;
            if (!w) continue;
            busy = 1; if ((int)d < 0) continue;
            if (d > longest) longest = d;
            if (d > 10000 && !(stuck & (1 << i))) { stuck |= 1 << i; printf("stuck %s, thread %lu\n", w, i); }
        }
        if (stop && !busy) break;
        Sleep(20);
    }
    for (i = 0; i < ms / 1000 && i < 4096; i++) secs += sec_seen[i] != 0;
    printf("ok: %lu ms, %ld opens, %ld lists, %ld reads (%ld with data), %ld requests, longest step %lu ms, seconds with a device %lu/%lu\n",
           GetTickCount() - t0, opens, lists, reads, done, ioctls, longest, secs, ms / 1000);
    return stuck ? 3 : 0;
}
