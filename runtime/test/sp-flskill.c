/* threads ended from outside while they run their FLS callbacks (the C runtime and .NET have such): Wine holds the
 * FLS lock there, and a kill left it taken, so the next FlsAlloc, FlsFree or thread end never came back.
 * usage: sp-flskill [threads]   exit code 1 = hung */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static volatile LONG left, step, ready;
static DWORD slot;

static void WINAPI gone( void *arg )
{
    int i;
    for (i = 0; i < 20; i++) Sleep( 0 );
}

static DWORD WINAPI worker( void *arg )
{
    FlsSetValue( slot, (void *)1 );
    ready = 1;  /* not ended before this: a kill inside the heap loses its lock on windows too */
    return 0;
}

static DWORD WINAPI run( void *arg )
{
    int i;
    for (i = 0; i < left; i++)
    {
        LARGE_INTEGER from, now, freq;
        DWORD other;
        HANDLE t;

        ready = 0;
        t = CreateThread( NULL, 0, worker, NULL, 0, NULL );
        while (!ready) YieldProcessor();
        QueryPerformanceFrequency( &freq );
        QueryPerformanceCounter( &from );
        do QueryPerformanceCounter( &now ); while ((now.QuadPart - from.QuadPart) * 1000000 / freq.QuadPart < i * 7 % 400);
        TerminateThread( t, 7 );
        WaitForSingleObject( t, INFINITE );
        CloseHandle( t );
        other = FlsAlloc( NULL );
        FlsFree( other );
        step = i + 1;
    }
    return 0;
}

int main( int argc, char **argv )
{
    HANDLE t;
    LONG seen = -1;

    left = argc > 1 ? atoi( argv[1] ) : 3000;
    slot = FlsAlloc( gone );
    t = CreateThread( NULL, 0, run, NULL, 0, NULL );
    while (WaitForSingleObject( t, 10000 ))
    {
        if (seen == step)
        {
            printf( "WRONG: hung after %ld of %ld threads\n", step, left );
            fflush( stdout );
            TerminateProcess( GetCurrentProcess(), 1 );
        }
        seen = step;
    }
    printf( "fine, %ld threads\n", step );
    return 0;
}
