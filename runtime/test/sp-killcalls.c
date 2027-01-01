/* threads ended from outside in the middle of plain system calls (files, folders, registry, views, memory, processes),
 * after each round the same calls have to answer still. Only ntdll's own calls and buffers on the stack or static ones, so
 * no lock of the program itself can be lost.
 * usage: sp-killcalls [rounds] [job]   exit code 1 = a call never came back */
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
#include <stdlib.h>

NTSTATUS NTAPI NtQueryDirectoryFile(HANDLE,HANDLE,PIO_APC_ROUTINE,void*,IO_STATUS_BLOCK*,void*,ULONG,ULONG,BOOLEAN,UNICODE_STRING*,BOOLEAN);
NTSTATUS NTAPI NtQueryAttributesFile(const OBJECT_ATTRIBUTES*,void*);
NTSTATUS NTAPI NtOpenKey(HANDLE*,ACCESS_MASK,const OBJECT_ATTRIBUTES*);
NTSTATUS NTAPI NtEnumerateKey(HANDLE,ULONG,int,void*,DWORD,DWORD*);
NTSTATUS NTAPI NtCreateSection(HANDLE*,ACCESS_MASK,const OBJECT_ATTRIBUTES*,const LARGE_INTEGER*,ULONG,ULONG,HANDLE);
NTSTATUS NTAPI NtMapViewOfSection(HANDLE,HANDLE,void**,ULONG_PTR,SIZE_T,const LARGE_INTEGER*,SIZE_T*,int,ULONG,ULONG);
NTSTATUS NTAPI NtUnmapViewOfSection(HANDLE,void*);
NTSTATUS NTAPI NtAllocateVirtualMemory(HANDLE,void**,ULONG_PTR,SIZE_T*,ULONG,ULONG);
NTSTATUS NTAPI NtFreeVirtualMemory(HANDLE,void**,SIZE_T*,ULONG);
NTSTATUS NTAPI NtProtectVirtualMemory(HANDLE,void**,SIZE_T*,ULONG,ULONG*);
NTSTATUS NTAPI NtQueryVirtualMemory(HANDLE,void*,int,void*,SIZE_T,SIZE_T*);
NTSTATUS NTAPI NtReadFile(HANDLE,HANDLE,PIO_APC_ROUTINE,void*,IO_STATUS_BLOCK*,void*,ULONG,LARGE_INTEGER*,ULONG*);
NTSTATUS NTAPI NtFlushVirtualMemory(HANDLE,const void**,SIZE_T*,ULONG);
#define ME ((HANDLE)(LONG_PTR)-1)

static volatile LONG answered;
static int only = -1;

static void attr( OBJECT_ATTRIBUTES *a, UNICODE_STRING *u, const WCHAR *name )
{
    u->Buffer = (WCHAR *)name; u->Length = lstrlenW( name ) * 2; u->MaximumLength = u->Length + 2;
    InitializeObjectAttributes( a, u, OBJ_CASE_INSENSITIVE, 0, NULL );
}
static HANDLE file( const WCHAR *name, ULONG options )
{
    OBJECT_ATTRIBUTES a; UNICODE_STRING u; IO_STATUS_BLOCK io; HANDLE h;
    attr( &a, &u, name );
    return NtCreateFile( &h, GENERIC_READ | SYNCHRONIZE, &a, &io, NULL, 0, 7, FILE_OPEN, options | FILE_SYNCHRONOUS_IO_NONALERT, NULL, 0 ) ? 0 : h;
}
static void files(void)
{
    char buf[4096]; IO_STATUS_BLOCK io; OBJECT_ATTRIBUTES a; UNICODE_STRING u; LARGE_INTEGER at = {{0}};
    HANDLE h = file( L"\\??\\C:\\windows\\system32\\NtDll.DLL", 0 );
    attr( &a, &u, L"\\??\\C:\\windows\\System32\\Nothing-Here.txt" );
    NtQueryAttributesFile( &a, buf );
    if (!h) return;
    NtReadFile( h, 0, NULL, NULL, &io, buf, sizeof(buf), &at, NULL );
    NtQueryInformationFile( h, &io, buf, sizeof(buf), 9 /* name */ );
    NtQueryVolumeInformationFile( h, &io, buf, sizeof(buf), 1 );
    NtQueryVolumeInformationFile( h, &io, buf, sizeof(buf), 5 );
    NtClose( h );
}
static void folders(void)
{
    char buf[4096]; IO_STATUS_BLOCK io; int i;
    HANDLE h = file( L"\\??\\C:\\windows\\system32", FILE_DIRECTORY_FILE );
    for (i = 0; h && i < 4; i++) NtQueryDirectoryFile( h, 0, NULL, NULL, &io, buf, sizeof(buf), 3, FALSE, NULL, FALSE );
    if (h) NtClose( h );
}
static void registry(void)
{
    char buf[1024]; OBJECT_ATTRIBUTES a; UNICODE_STRING u; HANDLE h; DWORD len; int i;
    attr( &a, &u, L"\\Registry\\Machine\\Software\\Microsoft\\Windows NT\\CurrentVersion" );
    if (NtOpenKey( &h, KEY_READ, &a )) return;
    for (i = 0; i < 5; i++) NtEnumerateKey( h, i, 0, buf, sizeof(buf), &len );
    NtClose( h );
}
static void views(void)
{
    HANDLE f = file( L"\\??\\C:\\windows\\system32\\user32.dll", FILE_NON_DIRECTORY_FILE ), s;
    void *at = NULL; SIZE_T size = 0; int image;
    for (image = 0; f && image < 2; image++)
    {
        if (NtCreateSection( &s, SECTION_ALL_ACCESS & ~SECTION_MAP_WRITE, NULL, NULL, PAGE_READONLY, image ? SEC_IMAGE : SEC_COMMIT, f )) continue;
        at = NULL; size = 0;
        if (NtMapViewOfSection( s, ME, &at, 0, 0, NULL, &size, 1, 0, PAGE_READONLY ) >= 0) NtUnmapViewOfSection( ME, at );
        NtClose( s );
    }
    if (f) NtClose( f );
}
static void memory(void)
{
    char info[256]; void *at = NULL; SIZE_T size = 1 << 20, got; ULONG old; HANDLE s; LARGE_INTEGER max = {{1 << 20}}; IO_STATUS_BLOCK io;
    if (!NtAllocateVirtualMemory( ME, &at, 0, &size, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE ))
    {
        *(volatile char *)at = 1;
        NtProtectVirtualMemory( ME, &at, &size, PAGE_READONLY, &old );
        NtQueryVirtualMemory( ME, at, 0, info, sizeof(info), &got );
        size = 0;
        NtFreeVirtualMemory( ME, &at, &size, MEM_RELEASE );
    }
    if (!NtCreateSection( &s, SECTION_ALL_ACCESS, NULL, &max, PAGE_READWRITE, SEC_COMMIT, 0 ))
    {
        at = NULL; size = 0;
        if (!NtMapViewOfSection( s, ME, &at, 0, 0, NULL, &size, 1, 0, PAGE_READWRITE ))
        {
            const void *from = at;
            *(volatile char *)at = 1;
            size = 4096;
            NtFlushVirtualMemory( ME, &from, &size, (ULONG_PTR)&io );
            NtQueryVirtualMemory( ME, at, 2, info, sizeof(info), &got );
            NtUnmapViewOfSection( ME, at );
        }
        NtClose( s );
    }
}
static void processes(void)
{
    static const int classes[] = { 0, 1, 3, 4, 18, 20, 23, 26, 27, 30, 31, 37, 43 }; char buf[2048]; ULONG len, i; HANDLE e;
    for (i = 0; i < sizeof(classes) / sizeof(*classes); i++) NtQueryInformationProcess( ME, classes[i], buf, sizeof(buf), &len );
    if (DuplicateHandle( ME, GetCurrentProcess(), ME, &e, 0, FALSE, DUPLICATE_SAME_ACCESS )) NtClose( e );
}

static void (*const jobs[])(void) = { files, folders, registry, views, memory, processes };
static const char *const names[] = { "files", "folders", "registry", "views", "memory", "processes" };
#define JOBS (int)(sizeof(jobs) / sizeof(*jobs))

static DWORD WINAPI worker( void *arg ) { for (;;) jobs[(INT_PTR)arg](); }
static DWORD WINAPI check( void *arg ) { int i; for (i = 0; i < 3; i++) jobs[(INT_PTR)arg](); answered = 1; return 0; }

int main( int argc, char **argv )
{
    int rounds = argc > 1 ? atoi( argv[1] ) : 200, r, j, i, bad = 0;
    if (argc > 2) only = atoi( argv[2] );
    for (j = 0; j < JOBS; j++)
    {
        if (only >= 0 && only != j) continue;
        for (r = 0; r < rounds; r++)
        {
            HANDLE t[4], c;
            LARGE_INTEGER from, now, freq;
            for (i = 0; i < 4; i++) t[i] = CreateThread( NULL, 0, worker, (void *)(INT_PTR)j, 0, NULL );
            QueryPerformanceFrequency( &freq );
            QueryPerformanceCounter( &from );
            do { SwitchToThread(); QueryPerformanceCounter( &now ); } while ((now.QuadPart - from.QuadPart) * 1000000 / freq.QuadPart < 1500 + r * 37 % 900);
            for (i = 0; i < 4; i++) TerminateThread( t[i], 7 );
            c = CreateThread( NULL, 0, check, (void *)(INT_PTR)j, 0, NULL );
            if (WaitForSingleObject( c, 8000 ))
            {
                printf( "WRONG: %s, no answer any more after round %d\n", names[j], r );
                fflush( stdout );
                bad = 1;
                TerminateProcess( GetCurrentProcess(), 1 );
            }
            CloseHandle( c );
            for (i = 0; i < 4; i++) { WaitForSingleObject( t[i], 5000 ); CloseHandle( t[i] ); }
        }
        printf( "%s: fine, %d rounds\n", names[j], rounds );
        fflush( stdout );
    }
    return bad;
}
