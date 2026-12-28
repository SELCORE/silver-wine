/* sp-exitwait: a program ends while one of its other threads holds a lock or is inside a thread pool
 * callback, and a DLL's DLL_PROCESS_DETACH then needs that lock or waits for that callback. The other
 * threads are gone by then, so nobody can ever wake it: Windows lets the wait end or ends the program,
 * Wine 11.0 waited for ever (the window closes, the process stays).
 *
 * sp-exitwait [rounds [mode]]: runs every mode as a child process, a line for each, exit code = bad modes.
 * Build (i686 for the 32-bit one), both files in one folder:
 *   x86_64-w64-mingw32-gcc -O2 -Wall -o sp-exitwait.exe sp-exitwait.c
 *   x86_64-w64-mingw32-gcc -O2 -Wall -shared -DSP_DLL -o sp-exitwait.dll sp-exitwait.c -lsynchronization
 */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define EXIT_CODE 42
#define LIMIT_MS  8000
#define EVENT_NAME L"sp-exitwait"

static HANDLE in_exit;  /* tells the parent that at_exit() ran */

#ifdef SP_DLL

static const char *mode = "";
static HANDLE ready;
static SRWLOCK srw = SRWLOCK_INIT;
static CONDITION_VARIABLE cv = CONDITION_VARIABLE_INIT;
static CRITICAL_SECTION cs;
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
static LONG value;
static PTP_WORK work;
static PTP_TIMER tp_timer;
static PTP_CLEANUP_GROUP group;
static HANDLE timer, queue, waiter, event;

static BOOL is( const char *name ) { return !strcmp( mode, name ); }

static BOOL CALLBACK once_proc( INIT_ONCE *o, void *arg, void **ctx )
{
    if (arg) return TRUE;
    SetEvent( ready );
    Sleep( INFINITE );
    return TRUE;
}

static DWORD WINAPI holder( void *arg )
{
    while (is( "srw-busy" ))
    {
        AcquireSRWLockExclusive( &srw );
        for (int i = 0; i < 2000; i++) YieldProcessor();
        ReleaseSRWLockExclusive( &srw );
        SetEvent( ready );
    }
    if (is( "srw-ex" ) || is( "srw-sh" )) AcquireSRWLockExclusive( &srw );
    if (is( "srw-rd" )) AcquireSRWLockShared( &srw );
    if (is( "cs" )) EnterCriticalSection( &cs );
    if (is( "once" )) InitOnceExecuteOnce( &once, once_proc, NULL, NULL );
    SetEvent( ready );
    Sleep( INFINITE );
    return 0;
}

static void CALLBACK work_proc( TP_CALLBACK_INSTANCE *i, void *ctx, TP_WORK *w ) { SetEvent( ready ); Sleep( INFINITE ); }
static void CALLBACK timer_proc( TP_CALLBACK_INSTANCE *i, void *ctx, TP_TIMER *t ) { SetEvent( ready ); Sleep( INFINITE ); }
static void CALLBACK old_proc( void *ctx, BOOLEAN fired ) { SetEvent( ready ); Sleep( INFINITE ); }

static void at_exit(void)
{
    LONG zero = 0;

    SetEvent( in_exit );
    if (is( "srw-ex" ) || is( "srw-rd" ) || is( "srw-busy" )) AcquireSRWLockExclusive( &srw );
    if (is( "srw-sh" )) AcquireSRWLockShared( &srw );
    if (is( "cs" )) EnterCriticalSection( &cs );
    if (is( "cv-srw" )) { AcquireSRWLockExclusive( &srw ); while (!value) SleepConditionVariableSRW( &cv, &srw, INFINITE, 0 ); }
    if (is( "cv-cs" )) { EnterCriticalSection( &cs ); while (!value) SleepConditionVariableCS( &cv, &cs, INFINITE ); }
    if (is( "cv-timed" ))  /* not a deadlock: has to end by itself with ERROR_TIMEOUT */
    {
        AcquireSRWLockExclusive( &srw );
        if (SleepConditionVariableSRW( &cv, &srw, 1000, 0 ) || GetLastError() != ERROR_TIMEOUT)
            ResetEvent( in_exit );
    }
    if (is( "addr" )) while (!value) WaitOnAddress( &value, &zero, sizeof(value), INFINITE );
    if (is( "once" )) InitOnceExecuteOnce( &once, once_proc, &value, NULL );
    if (is( "work" )) { WaitForThreadpoolWorkCallbacks( work, TRUE ); CloseThreadpoolWork( work ); }
    if (is( "tptimer" )) { SetThreadpoolTimer( tp_timer, NULL, 0, 0 ); WaitForThreadpoolTimerCallbacks( tp_timer, TRUE ); }
    if (is( "group" )) { CloseThreadpoolCleanupGroupMembers( group, TRUE, NULL ); CloseThreadpoolCleanupGroup( group ); }
    if (is( "queue" )) DeleteTimerQueueEx( queue, INVALID_HANDLE_VALUE );
    if (is( "timer" )) DeleteTimerQueueTimer( NULL, timer, INVALID_HANDLE_VALUE );
    if (is( "wait" )) UnregisterWaitEx( waiter, INVALID_HANDLE_VALUE );
}

BOOL WINAPI DllMain( HINSTANCE module, DWORD reason, void *reserved )
{
    if (reason == DLL_PROCESS_DETACH && *mode) at_exit();
    return TRUE;
}

__declspec(dllexport) int child( const char *arg )
{
    TP_CALLBACK_ENVIRON env;
    LARGE_INTEGER now = { .QuadPart = -1 };

    mode = arg;
    in_exit = OpenEventW( EVENT_ALL_ACCESS, FALSE, EVENT_NAME );
    ready = CreateEventW( NULL, FALSE, FALSE, NULL );
    event = CreateEventW( NULL, FALSE, TRUE, NULL );
    InitializeCriticalSection( &cs );
    InitializeThreadpoolEnvironment( &env );
    if (is( "work" )) SubmitThreadpoolWork( (work = CreateThreadpoolWork( work_proc, NULL, NULL )) );
    else if (is( "tptimer" )) SetThreadpoolTimer( (tp_timer = CreateThreadpoolTimer( timer_proc, NULL, NULL )), (FILETIME *)&now, 0, 0 );
    else if (is( "group" ))
    {
        group = CreateThreadpoolCleanupGroup();
        SetThreadpoolCallbackCleanupGroup( &env, group, NULL );
        SubmitThreadpoolWork( CreateThreadpoolWork( work_proc, NULL, &env ) );
    }
    else if (is( "timer" )) CreateTimerQueueTimer( &timer, NULL, old_proc, NULL, 0, 0, WT_EXECUTEDEFAULT );
    else if (is( "queue" )) CreateTimerQueueTimer( &timer, (queue = CreateTimerQueue()), old_proc, NULL, 0, 0, WT_EXECUTEDEFAULT );
    else if (is( "wait" )) RegisterWaitForSingleObject( &waiter, event, old_proc, NULL, INFINITE, WT_EXECUTEONLYONCE );
    else for (int i = is( "srw-busy" ) ? 4 : 1; i; i--) CloseHandle( CreateThread( NULL, 0, holder, NULL, 0, NULL ) );
    if (WaitForSingleObject( ready, 5000 )) return 99;
    Sleep( 20 );
    ExitProcess( EXIT_CODE );
}

#else

int main( int argc, char **argv )
{
    static const char *modes[] = { "none", "cs", "cv-timed", "queue", "srw-busy", "srw-ex", "srw-sh", "srw-rd", "cv-srw",
                                   "cv-cs", "addr", "once", "work", "tptimer", "group", "timer", "wait" };
    int rounds = argc > 1 ? atoi( argv[1] ) : 1, bad_modes = 0;
    unsigned int i;

    if (argc > 2 && !strcmp( argv[1], "child" ))
    {
        int (*child)( const char * ) = (void *)GetProcAddress( LoadLibraryA( "sp-exitwait.dll" ), "child" );
        return child ? child( argv[2] ) : 98;
    }
    in_exit = CreateEventW( NULL, TRUE, FALSE, EVENT_NAME );

    for (i = 0; i < ARRAYSIZE(modes); i++)
    {
        int n, hung = 0, wrong = 0, not_run = 0;
        DWORD code = 0, last = 0, start, longest = 0;

        if (argc > 2 && strcmp( argv[2], modes[i] )) continue;
        for (n = 0; n < rounds; n++)
        {
            char cmd[MAX_PATH + 40];
            STARTUPINFOA si = { sizeof(si) };
            PROCESS_INFORMATION pi;

            ResetEvent( in_exit );
            snprintf( cmd, sizeof(cmd), "\"%s\" child %s", argv[0], modes[i] );
            if (!CreateProcessA( NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi )) return 100;
            start = GetTickCount();
            if (WaitForSingleObject( pi.hProcess, LIMIT_MS )) { hung++; TerminateProcess( pi.hProcess, 1 ); WaitForSingleObject( pi.hProcess, 5000 ); }
            else if (GetExitCodeProcess( pi.hProcess, &code ) && code != EXIT_CODE) { wrong++; last = code; }
            start = GetTickCount() - start;
            if (start > longest) longest = start;
            if (WaitForSingleObject( in_exit, 0 )) not_run++;
            CloseHandle( pi.hThread );
            CloseHandle( pi.hProcess );
        }
        printf( "%-9s %s hung %d/%d wrong code %d", modes[i], hung || wrong || not_run ? "BAD" : "ok ", hung, rounds, wrong );
        if (wrong) printf( " (%#lx)", last );
        if (not_run) printf( " test did not run %d", not_run );
        printf( " longest %lu ms\n", longest );
        fflush( stdout );
        bad_modes += hung || wrong || not_run;
    }
    return bad_modes;
}

#endif
