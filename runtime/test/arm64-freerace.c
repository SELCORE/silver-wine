/* Memory that held code is freed, comes back at the same place with other code, and the new code has to run. Under an
 * x86 translator that is a question of forgetting the old translation in time, also when other threads free and
 * allocate plain memory meanwhile (fex/0014 lets those go on without the translator's lock).
 * Each code thread: allocates, writes a small function, runs it, changes it in place, runs it again, then decommits and
 * commits it again with new code or frees it. The plain threads do the same sizes without code, so addresses change
 * hands between code and plain all the time. A view of a section that holds other code is mapped at the freed place too:
 * that code is never written there, so nothing but the free tells the translator that the old one is gone.
 * x86_64-w64-mingw32-gcc -O2 -Wall arm64-freerace.c -o arm64-freerace.exe
 * arm64-freerace [seconds]. Exit code 1 when old code ran even once. "reused" has to be well above 0, or the run says
 * nothing. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

enum { CODE = 4, PLAIN = 4, SLOTS = 65536 };
static volatile LONG stop, wrong, runs, reused, next;
static HANDLE sections[8];
static volatile LONG mapped;
static volatile LONG was_plain[SLOTS], was_code[SLOTS];

static LONG slot( void *p ) { return ((ULONG_PTR)p >> 16) % SLOTS; }

/* mov eax, value; ret, with some calls of it so that it gets translated */
static void write_code( unsigned char *p, unsigned int value )
{
    p[0] = 0xb8;
    memcpy( p + 1, &value, 4 );
    p[5] = 0xc3;
}

static void run( unsigned char *p, unsigned int value, const char *what )
{
    unsigned int got = ((unsigned int (*)(void))p)();
    InterlockedIncrement( &runs );
    if (got == value) return;
    if (InterlockedIncrement( &wrong ) < 10) printf( "freerace: WRONG %s at %p: %u, not %u\n", what, p, got, value );
}

static DWORD WINAPI code( void *arg )
{
    unsigned int seed = (ULONG_PTR)arg;

    while (!stop)
    {
        SIZE_T size = ((seed = seed * 1103515245 + 12345) >> 16) % 4 ? 65536 : 1 << 20, at = (seed >> 8) % 16 * 4096;
        BOOL later = (seed >> 20) & 1;
        unsigned char *p = VirtualAlloc( NULL, size, MEM_RESERVE | MEM_COMMIT, later ? PAGE_READWRITE : PAGE_EXECUTE_READWRITE );
        unsigned int v = InterlockedIncrement( &next );
        DWORD old;

        if (!p) continue;
        if (was_plain[slot( p )] || was_code[slot( p )]) InterlockedIncrement( &reused );
        write_code( p + at, v );
        if (later) VirtualProtect( p, size, PAGE_EXECUTE_READWRITE, &old );
        run( p + at, v, "fresh code" );
        write_code( p + at, v = InterlockedIncrement( &next ) );
        run( p + at, v, "changed code" );
        if (seed & 0x400000)
        {
            VirtualFree( p, size, MEM_DECOMMIT );
            VirtualAlloc( p, size, MEM_COMMIT, PAGE_EXECUTE_READWRITE );
            write_code( p + at, v = InterlockedIncrement( &next ) );
            run( p + at, v, "code after a decommit" );
        }
        was_code[slot( p )] = 1;
        was_plain[slot( p )] = 0;
        VirtualFree( p, 0, MEM_RELEASE );
        if (seed & 0x800000)
        {
            unsigned int i = (seed >> 12) % 8;
            unsigned char *view = MapViewOfFileEx( sections[i], FILE_MAP_READ | FILE_MAP_EXECUTE, 0, 0, 65536, p );

            if (!view) continue;  /* another thread has the place already */
            InterlockedIncrement( &mapped );
            run( view + at, 0x70000000 + i, "code of a view" );
            UnmapViewOfFile( view );
        }
    }
    return 0;
}

static DWORD WINAPI plain( void *arg )
{
    unsigned int seed = (ULONG_PTR)arg;

    while (!stop)
    {
        SIZE_T size = ((seed = seed * 1103515245 + 12345) >> 16) % 4 ? 65536 : 1 << 20;
        unsigned char *p = VirtualAlloc( NULL, size, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE );

        if (!p) continue;
        memset( p, 0xcc, 65536 );
        was_plain[slot( p )] = 1;
        if (seed & 0x100000) VirtualFree( p, 65536, MEM_DECOMMIT );
        VirtualFree( p, 0, MEM_RELEASE );
    }
    return 0;
}

int main( int argc, char **argv )
{
    HANDLE t[CODE + PLAIN];
    int i, j;

    for (i = 0; i < 8; i++)
    {
        unsigned char *view;
        sections[i] = CreateFileMappingW( INVALID_HANDLE_VALUE, NULL, PAGE_EXECUTE_READWRITE, 0, 65536, NULL );
        if (!(view = MapViewOfFile( sections[i], FILE_MAP_WRITE, 0, 0, 65536 ))) return 2;
        for (j = 0; j < 16; j++) write_code( view + j * 4096, 0x70000000 + i );
        UnmapViewOfFile( view );
    }
    for (i = 0; i < CODE + PLAIN; i++)
        t[i] = CreateThread( NULL, 0, i < CODE ? code : plain, (void *)(ULONG_PTR)(i * 7919 + 1), 0, NULL );
    Sleep( (argc > 1 ? atoi( argv[1] ) : 10) * 1000 );
    stop = 1;
    if (WaitForMultipleObjects( CODE + PLAIN, t, TRUE, 20000 )) printf( "freerace: HANGS\n" ), wrong++;
    printf( "freerace: %ld runs, %ld at a place used before, %ld in views there, %ld wrong\n", runs, reused, mapped, wrong );
    fflush( stdout );
    TerminateProcess( GetCurrentProcess(), wrong ? 1 : 0 );
}
