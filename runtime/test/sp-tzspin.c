/* Silver Wine test: a thread that waits the way the official launcher's does, in a loop around the
 * clock. One turn of the loop is one QueryPerformanceCounter and twice a system time followed by
 * two GetTimeZoneInformation calls, which is what two local times of Qt cost under Wine: 4 time
 * zone calls and 6 system times, the mix seen in the launcher's profile. Made for silver_tzpoll in
 * runtime/build-wine.sh, which makes ntdll slow such a loop down in SilverPalaceLauncherGlobal.exe
 * and nowhere else, and there only once that program has started the game (a program whose name
 * begins with SilverPalaceClient): run this program under that name with and without "game", under
 * its own name, and with the edit turned off, and compare the lines.
 *   x86_64-w64-mingw32-gcc -O1 -o sp-tzspin.exe sp-tzspin.c
 *   cp sp-tzspin.exe SilverPalaceLauncherGlobal.exe
 *   cp sp-tzspin.exe SilverPalaceClient.exe
 *   wine SilverPalaceLauncherGlobal.exe game [test]      slowed
 *   wine SilverPalaceLauncherGlobal.exe [test]           not slowed: no game started
 *   wine sp-tzspin.exe game [test]                       not slowed: another program
 *   WINE_SILVER_TZPOLL=0 wine SilverPalaceLauncherGlobal.exe game [test]
 * "game" as the first word starts SilverPalaceClient.exe (this program's copy next to it, which
 * ends at once) before the test.
 * Tests:
 *   spin [seconds]      the loop for [seconds] (default 6): time zone calls per quarter second, then
 *                       the total, the seconds and the CPU time the thread used. Slowed down, the
 *                       counts fall to a few hundred after the first second.
 *   phases              the loop for 2.5 s, then three times a pause (0.3 s, 2 s, 6 s) and the loop
 *                       for 2.5 s again: each time it has to be found and slowed down anew, after
 *                       about a second.
 *   work                what must not get slower: 20,000 turns in one go (a job, not a wait), the
 *                       same job again 0.3 s after 1.5 s of the loop, then 2 s of turns with 100
 *                       microseconds of other work in each, and 200 single calls 10 ms apart.
 *   deadline [seconds]  a wait of [seconds] (default 3) written as this loop: how late it ends.
 * It opens no window and changes nothing. */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static double qpc_freq;

static double now_s(void)
{
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return c.QuadPart / qpc_freq;
}

static double cpu_s(void)
{
    FILETIME created, ended, kernel, user;
    if (!GetThreadTimes(GetCurrentThread(), &created, &ended, &kernel, &user)) return 0;
    return ((((ULONGLONG)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime) +
            (((ULONGLONG)user.dwHighDateTime << 32) | user.dwLowDateTime)) / 1e7;
}

/* One turn of the launcher's loop; returns the time it read at its start. */
static double turn(void)
{
    LARGE_INTEGER c;
    FILETIME ft;
    TIME_ZONE_INFORMATION tz;
    int i;

    QueryPerformanceCounter(&c);
    for (i = 0; i < 2; i++)
    {
        GetSystemTimeAsFileTime(&ft);
        GetTimeZoneInformation(&tz);
        GetTimeZoneInformation(&tz);
    }
    return c.QuadPart / qpc_freq;
}

static void spin(double seconds, double step, const char *label)
{
    unsigned max = (unsigned)(seconds / step) + 2, n = 0, i;
    unsigned *counts = calloc(max, sizeof(*counts));
    unsigned long long calls = 0, last = 0;
    double t0 = now_s(), c0 = cpu_s(), next = t0 + step, t;

    if (!counts) return;
    while ((t = turn()) - t0 < seconds)
    {
        while (t >= next)
        {
            if (n < max) counts[n++] = (unsigned)(calls - last);
            last = calls;
            next += step;
        }
        calls += 4;
    }
    t = now_s();
    printf("%s, time zone calls per %.2f s:", label, step);
    for (i = 0; i < n; i++) printf(" %u", counts[i]);
    printf(" | %llu calls in %.2f s, thread CPU %.2f s\n", calls, t - t0, cpu_s() - c0);
    fflush(stdout);
    free(counts);
}

static void job(const char *label)   /* a job, not a wait: a fixed number of turns */
{
    double t0 = now_s(), t;
    unsigned i;

    for (i = 0; i < 20000; i++) turn();
    t = now_s() - t0;
    printf("%s: %.3f s, %.1f us a turn\n", label, t, t * 1e6 / 20000);
    fflush(stdout);
}

static void busy(double seconds)   /* other work: uses the CPU, makes no time zone call */
{
    double t0 = now_s();
    while (now_s() - t0 < seconds) /* nothing */;
}

int main(int argc, char **argv)
{
    const char *test = argc > 1 ? argv[1] : "spin", *env = getenv("WINE_SILVER_TZPOLL");
    char path[MAX_PATH] = "", *name;
    LARGE_INTEGER f;
    int game = 0;

    QueryPerformanceFrequency(&f);
    qpc_freq = (double)f.QuadPart;
    GetModuleFileNameA(NULL, path, sizeof(path));
    name = strrchr(path, '\\') ? strrchr(path, '\\') + 1 : path;
    if (!strcmp(test, "child")) return 0;
    if (!strcmp(test, "game"))
    {
        char cmd[MAX_PATH + 16];
        STARTUPINFOA si;
        PROCESS_INFORMATION pi;

        memset(&si, 0, sizeof(si));
        si.cb = sizeof(si);
        snprintf(cmd, sizeof(cmd), "\"%.*sSilverPalaceClient.exe\" child", (int)(name - path), path);
        if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi))
        {
            printf("cannot start %s (error %lu): copy this program to SilverPalaceClient.exe next to it\n",
                   cmd, GetLastError());
            return 1;
        }
        WaitForSingleObject(pi.hProcess, 10000);
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        argc--;
        argv++;
        test = argc > 1 ? argv[1] : "spin";
        game = 1;
    }
    printf("%s, WINE_SILVER_TZPOLL=%s, %s, test %s\n", name, env ? env : "(not set)",
           game ? "SilverPalaceClient.exe started" : "no game started", test);
    fflush(stdout);

    if (!strcmp(test, "spin"))
        spin(argc > 2 ? atof(argv[2]) : 6, 0.25, "spin");
    else if (!strcmp(test, "phases"))
    {
        static const int pauses[] = { 300, 2000, 6000 };
        char label[64];
        unsigned i;

        spin(2.5, 0.25, "first 2.5 s");
        for (i = 0; i < sizeof(pauses) / sizeof(pauses[0]); i++)
        {
            Sleep(pauses[i]);
            snprintf(label, sizeof(label), "2.5 s after a pause of %d ms", pauses[i]);
            spin(2.5, 0.25, label);
        }
    }
    else if (!strcmp(test, "work"))
    {
        TIME_ZONE_INFORMATION tz;
        double t0, t, d, sum = 0, worst = 0;
        unsigned i, turns = 0;

        job("20,000 turns in one go");
        Sleep(1500);
        spin(1.5, 0.25, "1.5 s of the loop");
        Sleep(300);
        job("20,000 turns in one go, 0.3 s after the loop");
        t0 = now_s();
        while (now_s() - t0 < 2)
        {
            busy(0.0001);
            turn();
            turns++;
        }
        t = now_s() - t0;
        printf("turns with 100 us of other work: %u in %.2f s, %.1f us a turn\n", turns, t, t * 1e6 / turns);
        fflush(stdout);

        for (i = 0; i < 200; i++)
        {
            Sleep(10);
            t0 = now_s();
            GetTimeZoneInformation(&tz);
            d = now_s() - t0;
            sum += d;
            if (d > worst) worst = d;
        }
        printf("200 single calls 10 ms apart: %.1f us each, the slowest %.1f us\n", sum * 1e6 / 200, worst * 1e6);
    }
    else if (!strcmp(test, "deadline"))
    {
        double seconds = argc > 2 ? atof(argv[2]) : 3, c0 = cpu_s(), t0 = now_s(), end;
        unsigned long long turns = 0;

        while (turn() - t0 < seconds) turns++;
        end = now_s();
        printf("a wait of %.1f s: ended %.3f ms late after %llu turns, thread CPU %.2f s\n",
               seconds, (end - t0 - seconds) * 1e3, turns, cpu_s() - c0);
    }
    else
    {
        printf("usage: sp-tzspin.exe [spin [seconds] | phases | work | deadline [seconds]]\n");
        return 1;
    }
    fflush(stdout);
    return 0;
}
