/* Silver Wine test: does a program freeze when it changes or removes a window class with an icon while other threads
 * end? wine destroyed the class's small icon with the lock of all windows held. as long as the program has never set
 * a cursor that asks user32 for the wait cursor, which takes the loader lock, and an ending thread holds the loader
 * lock and wants the lock of all windows (imm32).
 *   x86_64-w64-mingw32-gcc -O1 -municode -o sp-classicon.exe sp-classicon.c
 *   wine sp-classicon.exe [rounds, default 2000]
 * No window is shown. Exit code: 0 = every call came back, 1 = frozen (not done after 20 s) or a call failed. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

static volatile LONG stop;

static DWORD WINAPI short_thread(void *arg)
{
    DestroyWindow(CreateWindowExW(0, L"static", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, 0, 0, NULL));  /* gives it an input context */
    return 0;
}

static DWORD WINAPI threads(void *arg)
{
    while (!stop)
    {
        HANDLE h[4];
        for (int i = 0; i < 4; i++) h[i] = CreateThread(NULL, 0, short_thread, NULL, 0, NULL);
        WaitForMultipleObjects(4, h, TRUE, INFINITE);
        for (int i = 0; i < 4; i++) CloseHandle(h[i]);
    }
    return 0;
}

int wmain(int argc, WCHAR **argv)
{
    static const WCHAR *modes[] = { L"set", L"remove" };
    int rounds = argc > 1 ? _wtoi(argv[1]) : 2000;
    HICON icon = LoadIconW(0, (WCHAR *)IDI_APPLICATION);
    WNDCLASSEXW wc = { sizeof(wc) };
    HANDLE other;

    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc < 3)
    {
        DWORD bad = 0, code;
        for (int i = 0; i < 2; i++)
        {
            WCHAR cmd[MAX_PATH + 64];
            STARTUPINFOW si = { sizeof(si) };
            PROCESS_INFORMATION pi;
            swprintf(cmd, ARRAYSIZE(cmd), L"\"%ls\" %d %ls", argv[0], rounds, modes[i]);
            if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) return 2;
            /* the parent watches the time: in a frozen program not even printf is sure to come back */
            if (WaitForSingleObject(pi.hProcess, 20000))
            {
                printf("%ls: FROZEN\n", modes[i]);
                TerminateProcess(pi.hProcess, 1);
                WaitForSingleObject(pi.hProcess, INFINITE);
            }
            GetExitCodeProcess(pi.hProcess, &code);
            bad |= code;
        }
        return bad;
    }
    other = CreateThread(NULL, 0, threads, NULL, 0, NULL);
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.lpszClassName = L"sp-classicon";
    wc.hIcon = icon;
    if (!wcscmp(argv[2], L"set"))
    {
        HWND hwnd;
        RegisterClassExW(&wc);
        hwnd = CreateWindowExW(0, wc.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, 0, 0, NULL);
        for (int i = 0; i < rounds; i++) SetClassLongPtrW(hwnd, GCLP_HICON, (LONG_PTR)icon);
        if (!GetClassLongPtrW(hwnd, GCLP_HICONSM)) { printf("set: the small icon is gone\n"); return 1; }
    }
    else for (int i = 0; i < rounds; i++)
    {
        if (!RegisterClassExW(&wc) || !UnregisterClassW(wc.lpszClassName, wc.hInstance))
        {
            printf("remove: failed, error %lu\n", GetLastError());
            return 1;
        }
    }
    stop = 1;
    WaitForSingleObject(other, 5000);
    printf("%ls: ok, %d rounds\n", argv[2], rounds);
    return 0;
}
