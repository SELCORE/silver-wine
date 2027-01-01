/* sp-exitrace: programs that end themselves while their other threads are deep in memory calls
 *
 * usage: sp-exitrace [programs]
 * A program that calls ExitProcess still runs code (DllMain and such) while its other threads are told to end.
 * Each one here takes and gives back memory in both places, and has to end with its own exit code.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int ending;

static void work( int n )
{
    int i;
    for (i = 0; i < n; i++)
    {
        char *p = VirtualAlloc( NULL, 65536 * (1 + i % 5), MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE );
        if (!p) ExitProcess( 50 );
        p[0] = p[65535] = 1;
        VirtualFree( p, 0, MEM_RELEASE );
    }
}

static DWORD WINAPI busy( void *arg ) { for (;;) work( 100 ); return 0; }

static LONG WINAPI crashed( EXCEPTION_POINTERS *info )
{
    char text[200];
    DWORD n;

    if (!ending || info->ExceptionRecord->ExceptionCode < 0x80000000) return EXCEPTION_CONTINUE_SEARCH;
    n = sprintf( text, "exception %lx at %p, address %p, thread %lx\n", info->ExceptionRecord->ExceptionCode,
                 info->ExceptionRecord->ExceptionAddress, (void *)info->ExceptionRecord->ExceptionInformation[1], GetCurrentThreadId() );
    WriteFile( GetStdHandle( STD_ERROR_HANDLE ), text, n, &n, NULL );
    TerminateProcess( GetCurrentProcess(), 43 );
    return EXCEPTION_CONTINUE_SEARCH;
}

/* runs inside ExitProcess, after the other threads were told to end */
static void WINAPI at_exit( void *arg )
{
    if (!ending) return;
    work( 2000 );
    TerminateProcess( GetCurrentProcess(), 42 );
}

int main( int argc, char **argv )
{
    int i, j, k, count = argc > 1 ? atoi( argv[1] ) : 100, wrong = 0, slow = 0;
    DWORD worst = 0;

    SetErrorMode( SEM_NOGPFAULTERRORBOX );
    if (argc > 1 && !strcmp( argv[1], "ends" ))
    {
        for (i = 0; i < 6; i++) CreateThread( NULL, 0, busy, NULL, 0, NULL );
        Sleep( atoi( argv[2] ) % 20 );
        AddVectoredExceptionHandler( TRUE, crashed );
        FlsSetValue( FlsAlloc( at_exit ), &ending );
        ending = 1;
        ExitProcess( 41 );   /* at_exit did not run */
    }
    for (i = 0; i < count; i += 4)
    {
        PROCESS_INFORMATION pi[4];
        DWORD start = GetTickCount();

        for (j = 0; j < 4; j++)
        {
            STARTUPINFOA si = { sizeof(si) };
            char cmd[MAX_PATH + 32], self[MAX_PATH];
            GetModuleFileNameA( NULL, self, MAX_PATH );
            sprintf( cmd, "\"%s\" ends %d", self, i + j );
            if (!CreateProcessA( NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi[j] )) { printf( "can't start\n" ); return 2; }
        }
        for (k = 0; k < 4; k++)
        {
            DWORD code = 0;
            if (WaitForSingleObject( pi[k].hProcess, 20000 )) { printf( "program %d never ends\n", i + k ); wrong++; TerminateProcess( pi[k].hProcess, 1 ); }
            else if (GetExitCodeProcess( pi[k].hProcess, &code ) && code != 42) { printf( "program %d ended with %lx\n", i + k, code ); wrong++; }
            CloseHandle( pi[k].hProcess );
            CloseHandle( pi[k].hThread );
        }
        start = GetTickCount() - start;
        if (start > worst) worst = start;
        if (start > 3000) slow++;
        fflush( stdout );
    }
    printf( "%d programs, %d wrong, slowest four %lu ms, %d over 3 s\n", i, wrong, worst, slow );
    return wrong != 0;
}
