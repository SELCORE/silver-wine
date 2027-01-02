/* One work object that is submitted n times in a row, its callbacks wait until all n of them run. Windows starts as many
 * threads as it takes. A pool that counts wrong leaves the last ones in the queue, and nobody is left to run them.
 * After that another work object is submitted while they all wait: it has to run too.
 * Every third round starts with a limit of one thread, which goes up when all of them are queued.
 * sp-poolshort [rounds]   Ends with 0 when nothing was left behind. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static LONG running, want;
static HANDLE all, go, other_done;

static void CALLBACK together( PTP_CALLBACK_INSTANCE inst, void *arg, PTP_WORK work )
{
    if (InterlockedIncrement( &running ) == want) SetEvent( all );
    WaitForSingleObject( go, INFINITE );
}
static void CALLBACK other( PTP_CALLBACK_INSTANCE inst, void *arg, PTP_WORK work ) { SetEvent( other_done ); }

int main( int argc, char **argv )
{
    int rounds = argc > 1 ? atoi( argv[1] ) : 20, short_of = 0, stuck = 0, over = 0;

    all = CreateEventW( NULL, FALSE, FALSE, NULL );
    go = CreateEventW( NULL, TRUE, FALSE, NULL );
    other_done = CreateEventW( NULL, FALSE, FALSE, NULL );
    for (int r = 0; r < rounds; r++)
    {
        PTP_POOL pool = CreateThreadpool( NULL );
        TP_CALLBACK_ENVIRON env;
        PTP_WORK a, b;

        InitializeThreadpoolEnvironment( &env );
        SetThreadpoolCallbackPool( &env, pool );
        a = CreateThreadpoolWork( together, NULL, &env );
        b = CreateThreadpoolWork( other, NULL, &env );
        running = 0;
        want = 2 + r % 7;
        ResetEvent( go );
        if (r % 3 == 2) SetThreadpoolThreadMaximum( pool, 1 );
        for (int i = 0; i < want; i++) SubmitThreadpoolWork( a );
        if (r % 3 == 2)
        {
            Sleep( 20 );
            if (running > 1) over++;
            SetThreadpoolThreadMaximum( pool, 50 );
        }
        if (WaitForSingleObject( all, 1000 )) short_of++;
        SubmitThreadpoolWork( b );
        if (WaitForSingleObject( other_done, 1000 )) stuck++;
        SetEvent( go );
        WaitForThreadpoolWorkCallbacks( a, FALSE );
        WaitForThreadpoolWorkCallbacks( b, FALSE );
        ResetEvent( all );
        ResetEvent( other_done );
        CloseThreadpoolWork( a );
        CloseThreadpoolWork( b );
        CloseThreadpool( pool );
    }
    printf( "%d rounds: in %d not all callbacks ran, in %d another one was stuck behind them, in %d more ran than allowed\n",
            rounds, short_of, stuck, over );
    return short_of || stuck || over;
}
