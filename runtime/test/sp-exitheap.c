/* a 32-bit program that ends while its threads are in calls that take memory from the 64-bit heap under it
 * (wow64 does for most calls). A thread ended halfway through that kept the heap lock, the exit hung for good.
 * usage: sp-exitheap [programs] [threads]   exit code 1 = a program hung or ended with the wrong code */
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
#include <stdlib.h>

static DWORD WINAPI worker( void *arg )
{
    static char buffers[64][65536];
    char *buffer = buffers[(ULONG_PTR)arg];
    ULONG len;
    HKEY key;
    for (;;)
    {
        NtQuerySystemInformation( SystemProcessInformation, buffer, 20000 + (ULONG_PTR)arg * 700, &len );
        GetFileAttributesW( L"C:\\windows\\nothing-here" );
        if (!RegOpenKeyExW( HKEY_LOCAL_MACHINE, L"Software\\Wine", 0, KEY_READ, &key )) RegCloseKey( key );
    }
}

/* runs in ExitProcess, when the other threads are gone */
static void WINAPI last( void *arg )
{
    static char buffer[65536];
    ULONG len, i;
    for (i = 0; i < 20; i++) NtQuerySystemInformation( SystemProcessInformation, buffer, 20000 + i * 700, &len );
}

int main( int argc, char **argv )
{
    int programs = argc > 1 ? atoi( argv[1] ) : 200, threads = argc > 2 ? atoi( argv[2] ) : 8, i, hung = 0, wrong = 0;
    char cmd[MAX_PATH + 32];

    if (programs < 0)
    {
        FlsSetValue( FlsAlloc( last ), (void *)1 );
        for (i = 0; i < threads; i++) CreateThread( NULL, 0, worker, (void *)(ULONG_PTR)i, 0, NULL );
        Sleep( 20 + GetCurrentProcessId() / 4 % 20 );
        ExitProcess( 33 );
    }
    GetModuleFileNameA( NULL, cmd, MAX_PATH );
    sprintf( cmd + strlen( cmd ), " -1 %d", threads );
    for (i = 0; i < programs; i++)
    {
        STARTUPINFOA si = { sizeof(si) };
        PROCESS_INFORMATION pi;
        DWORD code = 0;

        if (!CreateProcessA( NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi )) return 2;
        if (WaitForSingleObject( pi.hProcess, 8000 ))
        {
            hung++;
            TerminateProcess( pi.hProcess, 1 );
        }
        else if (!GetExitCodeProcess( pi.hProcess, &code ) || code != 33) wrong++;
        CloseHandle( pi.hProcess );
        CloseHandle( pi.hThread );
        if (hung >= 5) { i++; break; }
    }
    printf( "%s, %d programs, %d hung, %d with the wrong exit code\n", hung + wrong ? "WRONG" : "fine", i, hung, wrong );
    return hung + wrong > 0;
}
