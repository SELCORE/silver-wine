/* sp-killquery: threads that ask the system for its numbers are ended from outside, after that the same question has to be
 * answered still. A lock that one of them left behind stops everybody who asks later.
 *
 * usage: sp-killquery [rounds]
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static LONG (WINAPI *query)( ULONG, void *, ULONG, ULONG * );
static volatile LONG at, which;
static const ULONG classes[] = { 0, 1, 2, 3, 8, 16, 21, 23, 35, 42, 44, 45, 50, 57, 62, 66, 76, 88, 102, 107, 121, 123, 149, 152, 175, 5, 11 };
static char bufs[5][1 << 20];

static void ask( ULONG c, char *buf )
{
    ULONG size;

    if (query( c, buf, 1 << 18, &size ) == (LONG)0xc0000004) query( c, buf, size, &size );   /* some want the exact size */
}

static DWORD WINAPI asks( void *arg )
{
    for (;;) ask( which, arg );
    return 0;
}

static DWORD WINAPI watch( void *arg )
{
    for (;;)
    {
        LONG last = at;
        Sleep( 15000 );
        if (last != at) continue;
        printf( "nobody gets an answer to %ld any more, round %ld\n", which, at );
        fflush( stdout );
        TerminateProcess( GetCurrentProcess(), 1 );
    }
    return 0;
}

int main( int argc, char **argv )
{
    int i, j, rounds = argc > 1 ? atoi( argv[1] ) : 20, count = ARRAYSIZE(classes);
    HANDLE t[4];

    query = (void *)GetProcAddress( GetModuleHandleA( "ntdll" ), "NtQuerySystemInformation" );
    CloseHandle( CreateThread( NULL, 0, watch, NULL, 0, NULL ));
    for (j = 0; j < rounds * count; j++)
    {
        which = classes[j % count];
        for (i = 0; i < 4; i++) t[i] = CreateThread( NULL, 0x10000, asks, bufs[i], STACK_SIZE_PARAM_IS_A_RESERVATION, NULL );
        Sleep( j % 3 );
        for (i = 0; i < 4; i++) { TerminateThread( t[i], 1 ); WaitForSingleObject( t[i], 1000 ); CloseHandle( t[i] ); }
        ask( which, bufs[4] );
        at++;
    }
    printf( "fine, %d rounds\n", j );
    return 0;
}
