/* Silver Wine test: the pad watcher thread of xinput while another thread calls XInputEnable(FALSE)/(TRUE) in a
 * loop (1 ms apart) and the main thread polls the four pads, with sp-fakepad.c replugging a pad fast. Shows the
 * stuck watcher fixed by silver_pad_nowait (pad gone for good, no rescan) and, run with sp-padrelay.sh, the
 * name collisions fixed by silver_xinput_name / silver_hid_name. Run it on a copy of the Wine folder with a
 * throwaway prefix and the fast fake pad (SP_FAKEPAD_MS=5, the file flapping "r1 <n>", 0, 1, "r1 <n>" every 20 ms).
 *   x86_64-w64-mingw32-gcc -O1 -municode -o sp-padenloop.exe sp-padenloop.c
 *   i686-w64-mingw32-gcc -O1 -municode -o sp-padenloop-32.exe sp-padenloop.c
 *   wine sp-padenloop.exe <ms> [toggle 1|0] [stop toggling at ms, 0 = never] [stop toggling this many ms after "gone", 0 = never]
 * Lines: "ready", "gone <t>" once no pad was seen for 5 s, "back <t> gap <ms>" when one is seen again after that,
 * "togglestop <t>", then "ok: ..." with toggles, polls, the longest gap and the seconds with a pad.
 * Before the fixes: "gone" and no "back" in about half the 90 s runs (32 and 64-bit); with them the pad is there
 * every second. Exit 0 = ran to the end, 2 = setup failed, 4 = toggler did not stop. */
#include <windows.h>
#include <stdio.h>
typedef DWORD (WINAPI *get_state_t)(DWORD, void *);
typedef void (WINAPI *enable_t)(BOOL);
static get_state_t get_state; static enable_t enable;
static volatile LONG stop, toggles;
static volatile DWORD stop_at; static DWORD t0;
static DWORD WINAPI toggler(void *arg)
{
    while (!stop)
    {
        if (stop_at && GetTickCount() - t0 >= stop_at) { printf("togglestop %lu\n", GetTickCount() - t0); break; }
        enable(FALSE); enable(TRUE); InterlockedIncrement(&toggles); Sleep(1);
    }
    enable(TRUE); return 0;
}
int wmain(int argc, WCHAR **argv)
{
    HMODULE x = LoadLibraryW(L"xinput1_4.dll");
    DWORD ms = argc > 1 ? _wtoi(argv[1]) : 60000, polls = 0, seen = 0, i, last = 0, changes = 0;
    DWORD sec_with = 0, now, lastpad, gap = 0, first = 0, lastseen = 0, sec = 0, secs = 0, secpad = 0, gone = 0, gones = 0, backs = 0;
    int tog = argc > 2 ? _wtoi(argv[2]) : 1;
    BYTE s[64]; HANDLE t = NULL;
    setvbuf(stdout, NULL, _IONBF, 0);
    stop_at = argc > 3 ? _wtoi(argv[3]) : 0;
    DWORD after_gone = argc > 4 ? _wtoi(argv[4]) : 0;
    get_state = (get_state_t)(void *)GetProcAddress(x, "XInputGetState");
    enable = (enable_t)(void *)GetProcAddress(x, "XInputEnable");
    if (!get_state || !enable) return 2;
    get_state(0, s);
    printf("ready\n");
    t0 = GetTickCount(); lastpad = t0;
    if (tog) t = CreateThread(NULL, 0, toggler, NULL, 0, NULL);
    while (GetTickCount() - t0 < ms)
    {
        DWORD m = 0;
        for (i = 0; i < 4; i++) if (!get_state(i, s)) m |= 1 << i;
        now = GetTickCount();
        if (now - t0 >= (sec + 1) * 1000) { secs++; if (secpad) sec_with++; secpad = 0; sec = (now - t0) / 1000; }
        if (m)
        {
            if (gone) { printf("back %lu gap %lu\n", now - t0, now - lastpad); gone = 0; backs++; }
            seen++; secpad = 1; if (!first) first = now - t0 + 1; lastseen = now - t0;
            if (now - lastpad > gap) gap = now - lastpad;
            lastpad = now;
        }
        else if (!gone && now - lastpad > 5000) { printf("gone %lu\n", now - t0); gone = 1; gones++; if (after_gone && !stop_at) stop_at = now - t0 + after_gone; }
        if (m != last) { changes++; last = m; }
        polls++; Sleep(1);
    }
    stop = 1;
    if (t && WaitForSingleObject(t, 10000)) { printf("FAIL: toggler did not stop\n"); return 4; }
    now = GetTickCount(); if (now - lastpad > gap) gap = now - lastpad;
    printf("ok: %lu ms, %ld toggles, %lu polls, %lu with a pad, %lu changes, gap %lu ms, first %lu ms, last %lu ms, seconds with a pad %lu/%lu, gone %lu back %lu\n",
           now - t0, toggles, polls, seen, changes, gap, first ? first - 1 : 0, lastseen, sec_with, secs, gones, backs);
    return 0;
}
