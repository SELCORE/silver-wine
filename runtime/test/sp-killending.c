/* sp-killending: threads that are ended by another thread at the very moment they end by themselves. The program has to
 * live on: each of them counts once, not twice. Ends with 0 and "fine" when it did. Some are suspended first, some are
 * killed while they are suspended, some are only looked at and end by themselves.
 *
 * usage: sp-killending [threads]
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static volatile LONG go;

static DWORD WINAPI ends( void *arg )
{
    LONG turn = (LONG)(INT_PTR)arg;
    while (go != turn) YieldProcessor();
    return 0;
}

static void look( HANDLE t )
{
    CONTEXT ctx;
    ctx.ContextFlags = CONTEXT_FULL;
    GetThreadContext( t, &ctx );   /* fails when it is gone */
}

int main( int argc, char **argv )
{
    int i, j, count = argc > 1 ? atoi( argv[1] ) : 20000, killed = 0;

    for (i = 1; i <= count; i++)
    {
        HANDLE t = CreateThread( NULL, 0, ends, (void *)(INT_PTR)i, 0, NULL );
        DWORD code = 0;
        if (!t) { printf( "no thread %d, error %lu\n", i, GetLastError() ); return 1; }
        Sleep( 0 );
        go = i;
        for (j = 0; j < i % 400 * 10; j++) YieldProcessor();   /* a little later each time */
        switch (i % 5)
        {
        case 0: TerminateThread( t, 7 ); break;
        case 1: SuspendThread( t ); TerminateThread( t, 7 ); break;
        case 2: SuspendThread( t ); look( t ); TerminateThread( t, 7 ); break;
        case 3: SuspendThread( t ); look( t ); ResumeThread( t ); TerminateThread( t, 7 ); break;
        case 4: SuspendThread( t ); look( t ); ResumeThread( t ); break;
        }
        if (WaitForSingleObject( t, 20000 )) { printf( "thread %d never ends\n", i ); return 1; }
        if (GetExitCodeThread( t, &code ) && code == 7) killed++;
        CloseHandle( t );
    }
    printf( "fine, %d of %d were ended from outside\n", killed, count );
    return 0;
}
