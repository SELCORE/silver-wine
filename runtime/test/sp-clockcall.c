/* What QueryPerformanceCounter costs and whether it is right: never backwards in one thread or between threads, the
 * same rate as the system time, and the same value as another process gets.
 * x86_64-w64-mingw32-gcc -O2 sp-clockcall.c -o sp-clockcall.exe
 * prints ns per call, exit code = number of wrong things. `slow <ns>` fails when a call costs more than that. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static volatile LONG64 newest;
static volatile LONG back, stop;

static LONG64 now(void)
{
    LARGE_INTEGER t;
    QueryPerformanceCounter( &t );
    return t.QuadPart;
}

static DWORD WINAPI race( void *arg )
{
    while (!stop)
    {
        LONG64 seen = newest, t = now();
        if (t < seen) InterlockedIncrement( &back );
        for (;;)
        {
            LONG64 old = newest;
            if (t <= old || InterlockedCompareExchange64( &newest, t, old ) == old) break;
        }
    }
    return 0;
}

static LONG64 wall(void)
{
    FILETIME f;
    GetSystemTimePreciseAsFileTime( &f );
    return ((LONG64)f.dwHighDateTime << 32) | f.dwLowDateTime;
}

int main( int argc, char **argv )
{
    int i, bad = 0, n = 2000000;
    LONG64 a, b, w, last, inside[3];
    HANDLE t[4];
    double ns, drift;

    if (argc > 1 && !strcmp( argv[1], "child" )) return printf( "%lld\n", now() ), 0;

    for (i = 0; i < 1000; i++) now();
    a = last = now();
    for (i = 0; i < n; i++)
    {
        b = now();
        if (b < last) back++;
        last = b;
    }
    ns = (last - a) * 100.0 / n;
    printf( "clockcall: %.1f ns a call, %ld steps back in one thread\n", ns, back );
    if (back) bad++;
    if (argc > 2 && !strcmp( argv[1], "slow" ) && ns > atof( argv[2] )) printf( "clockcall: SLOW\n" ), bad++;

    back = 0;
    for (i = 0; i < 4; i++) t[i] = CreateThread( NULL, 0, race, NULL, 0, NULL );
    Sleep( 1500 );
    stop = 1;
    WaitForMultipleObjects( 4, t, TRUE, INFINITE );
    printf( "clockcall: %ld steps back between four threads\n", back );
    if (back) printf( "clockcall: WRONG\n" ), bad++;

    a = now(), w = wall();
    Sleep( 2000 );
    b = now(), w = wall() - w;
    drift = (double)(b - a - w) / w * 1e6;
    printf( "clockcall: 2 s apart, %.0f ppm from the system time\n", drift );
    if (drift > 500 || drift < -500) printf( "clockcall: WRONG\n" ), bad++;

    for (i = 0; i < 3; i++)
    {
        char cmd[MAX_PATH + 16], line[64] = "";
        FILE *p;
        GetModuleFileNameA( NULL, line, 0 );
        cmd[0] = '"';
        GetModuleFileNameA( NULL, cmd + 1, MAX_PATH );
        strcat( cmd, "\" child" );
        a = now();
        if (!(p = _popen( cmd, "r" ))) break;
        fgets( line, sizeof(line), p );
        _pclose( p );
        b = now();
        inside[i] = _atoi64( line );
        if (inside[i] < a || inside[i] > b)
            printf( "clockcall: WRONG, another process says %lld between %lld and %lld\n", inside[i], a, b ), bad++;
    }
    printf( "clockcall: %d wrong\n", bad );
    return bad;
}
