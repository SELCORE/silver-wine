/* A memory call whose result can't be written must fail alone: on a Wine that keeps its memory lock then, the next
 * memory call of any other thread never comes back.
 * x86_64-w64-mingw32-gcc -O2 sp-badresult.c -o sp-badresult.exe -lntdll
 * exit code = number of calls that left the others waiting (1, it stops at the first). */
#include <windows.h>
#include <winternl.h>
#include <stdio.h>

NTSTATUS NTAPI NtFreeVirtualMemory( HANDLE, void **, SIZE_T *, ULONG );
NTSTATUS NTAPI NtFlushVirtualMemory( HANDLE, const void **, SIZE_T *, ULONG );
NTSTATUS NTAPI NtQueryVirtualMemory( HANDLE, const void *, int, void *, SIZE_T, SIZE_T * );
NTSTATUS NTAPI NtGetWriteWatch( HANDLE, ULONG, void *, SIZE_T, void **, ULONG_PTR *, ULONG * );

struct cell { void *addr; SIZE_T size; };
static char *ro;

static struct cell *cell( void *addr, SIZE_T size )
{
    DWORD old;
    struct cell *c = (struct cell *)ro;
    VirtualProtect( ro, 4096, PAGE_READWRITE, &old );
    c->addr = addr;
    c->size = size;
    VirtualProtect( ro, 4096, PAGE_READONLY, &old );
    return c;
}

static DWORD WINAPI other( void *arg )
{
    void *p = VirtualAlloc( NULL, 65536, MEM_COMMIT, PAGE_READWRITE );
    return VirtualFree( p, 0, MEM_RELEASE ) ? 0 : 1;
}

static void check( const char *what, NTSTATUS status )
{
    HANDLE t = CreateThread( NULL, 0, other, NULL, 0, NULL );
    DWORD r = WaitForSingleObject( t, 5000 );
    printf( "badresult: %-10s status %08lx, another thread's call %s\n", what, (unsigned long)status, r ? "HANGS" : "works" );
    fflush( stdout );
    if (r) TerminateProcess( GetCurrentProcess(), 1 );
    CloseHandle( t );
}

int main( void )
{
    struct cell *c;
    char *p;
    ULONG_PTR count = 1;
    ULONG gran;
    void *first;

    ro = VirtualAlloc( NULL, 4096, MEM_COMMIT, PAGE_READWRITE );
    check( "control", 0 );
    p = VirtualAlloc( NULL, 65536, MEM_COMMIT, PAGE_READWRITE );
    c = cell( p, 0 );
    check( "free", NtFreeVirtualMemory( GetCurrentProcess(), &c->addr, &c->size, MEM_RELEASE ) );
    p = VirtualAlloc( NULL, 65536, MEM_COMMIT, PAGE_READWRITE );
    check( "query", NtQueryVirtualMemory( GetCurrentProcess(), p, 0, ro, sizeof(MEMORY_BASIC_INFORMATION), NULL ) );
    c = cell( p, 4096 );
    check( "flush", NtFlushVirtualMemory( GetCurrentProcess(), (const void **)&c->addr, &c->size, 0 ) );
    p = VirtualAlloc( NULL, 65536, MEM_COMMIT | MEM_RESERVE | MEM_WRITE_WATCH, PAGE_READWRITE );
    p[0] = 1;
    check( "watch", NtGetWriteWatch( GetCurrentProcess(), 0, p, 65536, (void **)ro, &count, &gran ) );
    first = p;
    (void)first;
    printf( "badresult: ok\n" );
    return 0;
}
