/* sp-exitmix: programs that end themselves while their threads are busy with files, the registry, sockets, windows,
 * the heap, timers, libraries, new threads and the system's numbers. Each has to end soon, with its own exit code.
 *
 * usage: sp-exitmix [programs]
 */
#define _WIN32_WINNT 0x0A00
#include <winsock2.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int ending, seed;

static void files( int n )
{
    char dir[MAX_PATH - 60], path[MAX_PATH], buf[5000];
    DWORD done;
    GetTempPathA( sizeof(dir), dir );
    sprintf( path, "%sexitmix-%lu-%lu", dir, GetCurrentProcessId(), GetCurrentThreadId() );
    while (n--)
    {
        HANDLE map, h = CreateFileA( path, GENERIC_READ | GENERIC_WRITE, 7, NULL, CREATE_ALWAYS, FILE_FLAG_DELETE_ON_CLOSE, NULL );
        void *view;
        WriteFile( h, memset( buf, n, sizeof(buf) ), sizeof(buf), &done, NULL );
        map = CreateFileMappingA( h, NULL, PAGE_READWRITE, 0, 70000, NULL );
        if ((view = MapViewOfFile( map, FILE_MAP_WRITE, 0, 0, 0 ))) { memset( view, n, 70000 ); UnmapViewOfFile( view ); }
        CloseHandle( map );
        CloseHandle( h );
    }
}

static void registry( int n )
{
    char name[60];
    sprintf( name, "Software\\exitmix-%lu", GetCurrentThreadId() );
    while (n--)
    {
        HKEY key;
        DWORD size = 4;
        if (RegCreateKeyExA( HKEY_CURRENT_USER, name, 0, NULL, REG_OPTION_VOLATILE, KEY_ALL_ACCESS, NULL, &key, NULL )) continue;
        RegSetValueExA( key, "a", 0, REG_DWORD, (BYTE *)&n, 4 );
        RegQueryValueExA( key, "a", NULL, NULL, (BYTE *)&size, &size );
        RegCloseKey( key );
        RegDeleteKeyA( HKEY_CURRENT_USER, name );
    }
}

static void sockets( int n )
{
    while (n--)
    {
        struct sockaddr_in a = { AF_INET };
        int len = sizeof(a);
        char c = 1;
        SOCKET s = socket( AF_INET, SOCK_DGRAM, 0 ), t = socket( AF_INET, SOCK_DGRAM, 0 );
        a.sin_addr.s_addr = htonl( INADDR_LOOPBACK );
        bind( s, (struct sockaddr *)&a, sizeof(a) );
        getsockname( s, (struct sockaddr *)&a, &len );
        sendto( t, &c, 1, 0, (struct sockaddr *)&a, sizeof(a) );
        closesocket( t );
        closesocket( s );
    }
}

static void windows( int n )
{
    while (n--)
    {
        HWND w = CreateWindowA( "static", "exitmix", WS_POPUP, 0, 0, 10, 10, 0, 0, 0, 0 );
        HDC dc = GetDC( w ), mem = CreateCompatibleDC( dc );
        HBITMAP bmp = CreateCompatibleBitmap( dc, 64, 64 );
        MSG msg;
        SelectObject( mem, bmp );
        PatBlt( mem, 0, 0, 64, 64, BLACKNESS );
        PostMessageA( w, WM_USER, 0, 0 );
        while (PeekMessageA( &msg, 0, 0, 0, PM_REMOVE )) DispatchMessageA( &msg );
        DeleteDC( mem );
        DeleteObject( bmp );
        ReleaseDC( w, dc );
        DestroyWindow( w );
    }
}

static void heap( int n )
{
    void *p[20] = {0};
    int i;
    while (n--) for (i = 0; i < 20; i++) { HeapFree( GetProcessHeap(), 0, p[i] ); p[i] = HeapAlloc( GetProcessHeap(), 0, 50u << (n + i) % 15 ); }
    for (i = 0; i < 20; i++) HeapFree( GetProcessHeap(), 0, p[i] );
}

static void numbers( int n )
{
    static LONG (WINAPI *query)( ULONG, void *, ULONG, ULONG * );
    char *buf = HeapAlloc( GetProcessHeap(), 0, 1 << 20 );
    ULONG size;
    if (!query) query = (void *)GetProcAddress( GetModuleHandleA( "ntdll" ), "NtQuerySystemInformation" );
    for (n = (n + 4) / 5; buf && n; n--)   /* slow */
    {
        TIME_ZONE_INFORMATION zone;
        query( 5, buf, 1 << 20, &size );    /* all processes and threads */
        query( 11, buf, 1 << 20, &size );   /* modules */
        GetTimeZoneInformation( &zone );
    }
    HeapFree( GetProcessHeap(), 0, buf );
}

static void CALLBACK fired( PTP_CALLBACK_INSTANCE inst, void *arg, PTP_TIMER timer ) { heap( 1 ); }
static void timers( int n )
{
    while (n--)
    {
        LARGE_INTEGER now = {0};
        PTP_TIMER t = CreateThreadpoolTimer( fired, NULL, NULL );
        if (!t) continue;
        SetThreadpoolTimer( t, (FILETIME *)&now, 0, 0 );
        SwitchToThread();
        CloseThreadpoolTimer( t );
    }
}

static DWORD WINAPI short_life( void *arg ) { heap( 2 ); return 0; }
static void threads( int n ) { while (n--) { HANDLE t = CreateThread( NULL, 0, short_life, NULL, 0, NULL ); if (n & 1) WaitForSingleObject( t, 100 ); CloseHandle( t ); } }

static void libraries( int n )
{
    static const char *names[] = { "version", "winmm", "cabinet", "dbghelp", "iphlpapi" };
    while (n--) FreeLibrary( LoadLibraryA( names[n % 5] ) );
}

static void (*const jobs[])( int ) = { files, registry, sockets, windows, heap, numbers, timers, threads, libraries };

static DWORD WINAPI busy( void *arg ) { for (;;) jobs[(INT_PTR)arg % ARRAYSIZE(jobs)]( 20 ); return 0; }

static void WINAPI at_exit( void *arg )
{
    int i;
    if (!ending) return;
    for (i = 0; i < 5; i++) jobs[(seed + i) % 6]( 5 );   /* no new threads or timers any more at this point */
    TerminateProcess( GetCurrentProcess(), 42 );
}

static LONG WINAPI crashed( EXCEPTION_POINTERS *info )
{
    EXCEPTION_RECORD *r = info->ExceptionRecord;
    char text[300], name[MAX_PATH] = "?";
    HMODULE module = NULL;
    DWORD n;

    if (r->ExceptionCode < 0xc0000000 && r->ExceptionCode != 0x80000101) return EXCEPTION_CONTINUE_SEARCH;
    if (GetModuleHandleExA( 6, r->ExceptionAddress, &module )) GetModuleFileNameA( module, name, MAX_PATH );
    n = sprintf( text, "exception %lx at %s+%p, address %p, ending %d, seed %d\n", r->ExceptionCode, name,
                 (void *)((char *)r->ExceptionAddress - (char *)module), (void *)r->ExceptionInformation[1], ending, seed );
    WriteFile( GetStdHandle( STD_ERROR_HANDLE ), text, n, &n, NULL );
    TerminateProcess( GetCurrentProcess(), 43 );
    return EXCEPTION_CONTINUE_SEARCH;
}

int main( int argc, char **argv )
{
    int i, j, k, count = argc > 1 ? atoi( argv[1] ) : 100, wrong = 0;
    DWORD worst = 0;

    SetErrorMode( SEM_NOGPFAULTERRORBOX );
    if (argc > 2 && !strcmp( argv[1], "ends" ))
    {
        WSADATA data;
        seed = atoi( argv[2] );
        AddVectoredExceptionHandler( TRUE, crashed );
        WSAStartup( 0x202, &data );
        for (i = 0; i < 9; i++) CreateThread( NULL, 0, busy, (void *)(INT_PTR)(seed % 9 ? i : seed / 9), 0, NULL );
        Sleep( seed * 7 % 60 );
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
        fflush( stdout );
    }
    printf( "%d programs, %d wrong, slowest four %lu ms\n", i, wrong, worst );
    return wrong != 0;
}
