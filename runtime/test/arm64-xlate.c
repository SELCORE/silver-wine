/* arm64-xlate.c: one x86_64 program to compare the x64 translators an arm64 Wine can load (FEX and Apple's
 * CrossArchitecture). No window, no graphics. Run by arm64-xlate.sh; every case also passes on a plain x86_64 Wine,
 * which is how the expectations were checked.
 *   arm64-xlate.exe who                 prints the translator DLL this process runs under
 *   arm64-xlate.exe <case> [break]      a check: exit 0 and "ok", or exit 1 and a FAIL line. With "break" the case is
 *                                       broken on purpose and must FAIL; a case without a break form exits with 2
 *   arm64-xlate.exe speed [ms]          one line per measurement: "speed <name> <median> <best> <unit>" (lower is better)
 * Build: x86_64-w64-mingw32-clang -O2 -Wall -Wextra -o arm64-xlate.exe arm64-xlate.c -lntdll */
#define _WIN32_WINNT 0x0a00
#include <windows.h>
#include <immintrin.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ARRAY(a) (sizeof(a) / sizeof((a)[0]))
#define FAIL(...) (printf( "FAIL " __VA_ARGS__ ), printf( "\n" ), 1)
#define NOINLINE __attribute__((noinline))

static int broken;                 /* the "break" form of a case */
static volatile uint64_t sink;

static double now_ns(void)
{
    static LARGE_INTEGER freq;
    LARGE_INTEGER t;
    if (!freq.QuadPart) QueryPerformanceFrequency( &freq );
    QueryPerformanceCounter( &t );
    return t.QuadPart * 1e9 / freq.QuadPart;
}

static unsigned char *rwx( SIZE_T size )
{
    unsigned char *p = VirtualAlloc( NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE );
    if (!p) { printf( "FAIL VirtualAlloc %lu\n", GetLastError() ); exit( 1 ); }
    return p;
}

typedef uint32_t (*code_fn)(void);

/* mov eax, value; ret */
static void put_return( unsigned char *p, uint32_t value )
{
    p[0] = 0xb8;
    memcpy( p + 1, &value, 4 );
    p[5] = 0xc3;
}

/* ---- who ---- */

static int case_who(void)
{
    static const char *const names[] = { "xtajit64.dll", "libcrossarchitecture.dll" };
    int found = 0;
    for (unsigned int i = 0; i < ARRAY(names); i++)
        if (GetModuleHandleA( names[i] )) { printf( "translator %s\n", names[i] ); found++; }
    if (!found) printf( "translator none\n" );
    return found > 1 ? FAIL( "two translators in one process" ) : 0;
}

/* ---- unwind: a hardware fault, caught by an unwind, must hand back the caller's nonvolatile registers ---- */

static DWORD seen_code;
static ULONG64 seen_rip;
extern char unwind_target[], fault_null_at[], fault_int3_at[], fault_ud2_at[], fault_div_at[], fault_guard_at[];
void fault_null(void); void fault_int3(void); void fault_ud2(void); void fault_div(void); void fault_guard(void);
int unwind_run( void (*fault)(void), uint64_t *out );
static unsigned char *guard_page;

__attribute__((used)) EXCEPTION_DISPOSITION unwind_handler( EXCEPTION_RECORD *rec, void *frame, CONTEXT *ctx,
                                                            DISPATCHER_CONTEXT *disp )
{
    if (rec->ExceptionFlags & (EXCEPTION_UNWINDING | EXCEPTION_EXIT_UNWIND)) return ExceptionContinueSearch;
    seen_code = rec->ExceptionCode;
    seen_rip = ctx->Rip;
    RtlUnwindEx( frame, unwind_target, rec, (void *)1, ctx, disp->HistoryTable );
    return ExceptionContinueSearch;
}

__attribute__((used)) static unsigned char *get_guard_page(void) { return guard_page; }

/* unwind_run puts known values in the nonvolatile registers and calls a function that saves them, overwrites them
 * and faults. The handler unwinds to unwind_target, which stores what the registers hold now. */
asm( ".text\n"
     ".globl unwind_run\n.def unwind_run; .scl 2; .type 32; .endef\n"
     ".seh_proc unwind_run\n"
     "unwind_run:\n"
     "  pushq %rbx\n .seh_pushreg %rbx\n  pushq %rsi\n .seh_pushreg %rsi\n  pushq %rdi\n .seh_pushreg %rdi\n"
     "  pushq %rbp\n .seh_pushreg %rbp\n  pushq %r12\n .seh_pushreg %r12\n  pushq %r13\n .seh_pushreg %r13\n"
     "  pushq %r14\n .seh_pushreg %r14\n  pushq %r15\n .seh_pushreg %r15\n"
     "  subq $0x48, %rsp\n .seh_stackalloc 0x48\n"
     "  movaps %xmm6, 0x20(%rsp)\n .seh_savexmm %xmm6, 0x20\n"
     ".seh_handler unwind_handler, @except\n"
     ".seh_endprologue\n"
     "  movq %rdx, 0x30(%rsp)\n"
     "  movq %rcx, %rax\n"
     "  movq $0x1111, %rbx\n  movq $0x2222, %rsi\n  movq $0x3333, %rdi\n  movq $0x4444, %rbp\n"
     "  movq $0x5555, %r12\n  movq $0x6666, %r13\n  movq $0x7777, %r14\n  movq $0x8888, %r15\n"
     "  movq %r15, %xmm6\n"
     "  callq *%rax\n"
     "  xorl %eax, %eax\n"
     ".globl unwind_target\nunwind_target:\n"
     "  movq 0x30(%rsp), %rdx\n"
     "  movq %rbx, 0(%rdx)\n  movq %rsi, 8(%rdx)\n  movq %rdi, 16(%rdx)\n  movq %rbp, 24(%rdx)\n"
     "  movq %r12, 32(%rdx)\n  movq %r13, 40(%rdx)\n  movq %r14, 48(%rdx)\n  movq %r15, 56(%rdx)\n"
     "  movq %xmm6, 64(%rdx)\n"
     "  movaps 0x20(%rsp), %xmm6\n"
     "  addq $0x48, %rsp\n"
     "  popq %r15\n  popq %r14\n  popq %r13\n  popq %r12\n  popq %rbp\n  popq %rdi\n  popq %rsi\n  popq %rbx\n"
     "  retq\n"
     ".seh_endproc\n" );

#define FAULT(name, code) \
    asm( ".text\n.globl fault_" name "\n.def fault_" name "; .scl 2; .type 32; .endef\n.seh_proc fault_" name "\n" \
         "fault_" name ":\n" \
         "  pushq %rbx\n .seh_pushreg %rbx\n  pushq %rsi\n .seh_pushreg %rsi\n  pushq %r12\n .seh_pushreg %r12\n" \
         "  pushq %r15\n .seh_pushreg %r15\n  subq $0x28, %rsp\n .seh_stackalloc 0x28\n.seh_endprologue\n" \
         "  callq get_guard_page\n  movq %rax, %r8\n" \
         "  xorl %ebx, %ebx\n  xorl %esi, %esi\n  xorl %r12d, %r12d\n  xorl %r15d, %r15d\n  xorl %edx, %edx\n" \
         ".globl fault_" name "_at\nfault_" name "_at:\n  " code "\n  nop\n" \
         "  addq $0x28, %rsp\n  popq %r15\n  popq %r12\n  popq %rsi\n  popq %rbx\n  retq\n.seh_endproc\n" )
FAULT( "null", "movq (%rbx), %rax" );
FAULT( "int3", "int3" );
FAULT( "ud2", "ud2" );
FAULT( "div", "divl %ebx" );
FAULT( "guard", "movb (%r8), %al" );

static int case_unwind(void)
{
    static const struct { const char *name; void (*fn)(void); char *at; DWORD code; } t[] =
    {
        { "null read", fault_null, fault_null_at, EXCEPTION_ACCESS_VIOLATION },
        { "int3", fault_int3, fault_int3_at, EXCEPTION_BREAKPOINT },
        { "ud2", fault_ud2, fault_ud2_at, EXCEPTION_ILLEGAL_INSTRUCTION },
        { "divide by zero", fault_div, fault_div_at, EXCEPTION_INT_DIVIDE_BY_ZERO },
        { "guard page", fault_guard, fault_guard_at, STATUS_GUARD_PAGE_VIOLATION },
    };
    static const uint64_t want[9] = { 0x1111, 0x2222, 0x3333, 0x4444, 0x5555, 0x6666, 0x7777, 0x8888, 0x8888 };
    static const char *const reg[9] = { "rbx", "rsi", "rdi", "rbp", "r12", "r13", "r14", "r15", "xmm6" };
    int bad = 0;

    if (!(guard_page = VirtualAlloc( NULL, 0x1000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE )))
        return FAIL( "VirtualAlloc %lu", GetLastError() );
    for (unsigned int i = 0; i < ARRAY(t); i++)
    {
        for (int round = 0; round < 200 && !bad; round++)
        {
            uint64_t out[9] = { 0 };
            DWORD old;
            seen_code = 0;
            VirtualProtect( guard_page, 0x1000, PAGE_READWRITE | PAGE_GUARD, &old );
            unwind_run( t[i].fn, out );
            if (broken) out[4] ^= 1;
            if (seen_code != t[i].code) bad = FAIL( "%s: exception %08lx, not %08lx", t[i].name, seen_code, t[i].code );
            else if (seen_rip != (ULONG64)t[i].at)
                bad = FAIL( "%s: reported %+lld bytes from the instruction", t[i].name, (long long)(seen_rip - (ULONG64)t[i].at) );
            for (int r = 0; r < 9; r++)
                if (out[r] != want[r]) bad = FAIL( "%s: %s is %llx after the unwind, not %llx (round %d)", t[i].name, reg[r],
                                                  (unsigned long long)out[r], (unsigned long long)want[r], round );
        }
        if (bad) return bad;
    }
    return 0;
}

/* ---- resume: a handler repairs the fault and the program goes on with all of its registers, ymm uppers included ---- */

static unsigned char *resume_page;

static LONG CALLBACK resume_handler( EXCEPTION_POINTERS *ptrs )
{
    DWORD old;
    if (ptrs->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION) return EXCEPTION_CONTINUE_SEARCH;
    if ((unsigned char *)ptrs->ExceptionRecord->ExceptionInformation[1] != resume_page) return EXCEPTION_CONTINUE_SEARCH;
    VirtualProtect( resume_page, 0x1000, PAGE_READWRITE, &old );
    return EXCEPTION_CONTINUE_EXECUTION;
}

__attribute__((target("avx"))) static int case_resume(void)
{
    void *veh;
    int bad = 0;

    if (!__builtin_cpu_supports( "avx" )) { printf( "no avx here\n" ); return 0; }
    resume_page = VirtualAlloc( NULL, 0x1000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE );
    veh = AddVectoredExceptionHandler( 1, resume_handler );
    for (int round = 0; round < 2000 && !bad; round++)
    {
        uint64_t in[4] = { round, ~round, round * 3ull, 0x0123456789abcdefull }, out[4];
        uint64_t a = round, b = round * 7ull, value = round;
        DWORD old;
        VirtualProtect( resume_page, 0x1000, PAGE_READONLY, &old );
        asm volatile( "vmovdqu %[in], %%ymm9\n\t"
                      "stc\n\t"
                      "movq %[value], (%[page])\n\t"     /* faults, then runs again */
                      "adcq $0, %[a]\n\t"                /* the carry must survive */
                      "vmovdqu %%ymm9, %[out]\n\t"
                      "vzeroupper"
                      : [out] "=m" (out), [a] "+r" (a), [b] "+r" (b)
                      : [in] "m" (in), [value] "r" (value), [page] "r" (resume_page) : "xmm9", "cc", "memory" );
        if (broken) out[3]++;
        if (memcmp( in, out, sizeof(in) )) bad = FAIL( "ymm9 changed across a repaired fault (round %d)", round );
        if (a != round + 1ull || b != round * 7ull) bad = FAIL( "registers or carry changed (round %d)", round );
        if (*(uint64_t *)resume_page != value) bad = FAIL( "the write was lost (round %d)", round );
    }
    RemoveVectoredExceptionHandler( veh );
    return bad;
}

/* ---- code that changes ---- */

static int code_rounds( unsigned char *write, unsigned char *run, int flush, const char *what )
{
    int stale = 0, rounds = 2000;
    for (int i = 0; i < rounds; i++)
    {
        put_return( write, i );
        if (flush) FlushInstructionCache( GetCurrentProcess(), run, 6 );
        if (((code_fn)run)() != (uint32_t)(broken ? i + 1 : i)) stale++;
    }
    return stale ? FAIL( "%s: old code ran in %d of %d rounds", what, stale, rounds ) : 0;
}

/* x86 needs no flush when code is rewritten in place */
static int case_smc(void) { unsigned char *p = rwx( 0x1000 ); return code_rounds( p, p, 0, "rewritten in place" ); }

/* the page is made writable, changed, made executable again: what a JIT and a packer do */
static int case_smcprot(void)
{
    unsigned char *p = rwx( 0x1000 );
    int stale = 0;
    DWORD old;
    for (int i = 0; i < 2000; i++)
    {
        VirtualProtect( p, 0x1000, PAGE_READWRITE, &old );
        put_return( p, i );
        VirtualProtect( p, 0x1000, PAGE_EXECUTE_READ, &old );
        if (((code_fn)p)() != (uint32_t)(broken ? i + 1 : i)) stale++;
    }
    return stale ? FAIL( "old code ran in %d of 2000 rounds", stale ) : 0;
}

/* one section, two views: written through one, run through the other, flushed as Windows asks */
static int case_dualmap(void)
{
    HANDLE map = CreateFileMappingA( INVALID_HANDLE_VALUE, NULL, PAGE_EXECUTE_READWRITE, 0, 0x10000, NULL );
    unsigned char *w = map ? MapViewOfFile( map, FILE_MAP_WRITE, 0, 0, 0 ) : NULL;
    unsigned char *x = map ? MapViewOfFile( map, FILE_MAP_READ | FILE_MAP_EXECUTE, 0, 0, 0 ) : NULL;
    if (!w || !x) return FAIL( "no views %lu", GetLastError() );
    return code_rounds( w, x, 1, "second view, flushed" );
}

/* the page is freed and allocated again, mostly at the same address, with other code in it */
static int case_reuse(void)
{
    unsigned char *base = rwx( 0x10000 );
    int stale = 0;
    for (int i = 0; i < 1000; i++)
    {
        unsigned char *p;
        VirtualFree( base, 0, MEM_RELEASE );
        p = VirtualAlloc( base, 0x10000, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE );
        if (!p) { p = rwx( 0x10000 ); }
        base = p;
        put_return( p, i );
        if (((code_fn)p)() != (uint32_t)(broken ? i + 1 : i)) stale++;
    }
    return stale ? FAIL( "old code ran in %d of 1000 rounds", stale ) : 0;
}

/* ---- datamap: DLL files mapped as plain data, as a signature check does ---- */

static int case_datamap(void)
{
    WIN32_FIND_DATAA find;
    char dir[MAX_PATH], path[2 * MAX_PATH];
    unsigned int n = 0;
    HANDLE h;

    GetSystemDirectoryA( dir, sizeof(dir) );
    snprintf( path, sizeof(path), "%s\\*.dll", dir );
    if ((h = FindFirstFileA( path, &find )) == INVALID_HANDLE_VALUE) return FAIL( "no DLLs" );
    do
    {
        HANDLE file, map;
        unsigned char *view = NULL;
        snprintf( path, sizeof(path), "%s\\%s", dir, find.cFileName );
        file = CreateFileA( path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, 0 );
        if (file == INVALID_HANDLE_VALUE) continue;
        if ((map = CreateFileMappingA( file, NULL, PAGE_READONLY, 0, 0, NULL )))
        {
            view = MapViewOfFile( map, FILE_MAP_READ, 0, 0, 0 );
            CloseHandle( map );
        }
        CloseHandle( file );
        if (!view) continue;
        if (view[0] != 'M' || view[1] != 'Z') return FAIL( "%s does not read as a DLL", find.cFileName );
        for (DWORD i = 0; i < find.nFileSizeLow; i += 0x1000) sink += view[i];
        UnmapViewOfFile( view );
        n++;
    } while (FindNextFileA( h, &find ));
    FindClose( h );
    printf( "%u DLLs\n", n );
    return n > 100 ? 0 : FAIL( "only %u DLLs mapped", n );
}

/* ---- threads ---- */

static volatile LONG stop_flag, ready;

static DWORD WINAPI spin_thread( void *arg )
{
    (void)arg;
    InterlockedIncrement( &ready );
    /* no call, no pause: the translated loop is all there is */
    asm volatile( "1: cmpl $0, %0\n\t je 1b" :: "m" (stop_flag) : "cc" );
    return 0;
}

/* a thread in a tight loop must take every suspend and report its context */
static int case_suspend(void)
{
    HANDLE t = CreateThread( NULL, 0, spin_thread, NULL, 0, NULL );
    int bad = 0;
    double slow = 0;

    while (!ready) Sleep( 0 );
    for (int i = 0; i < 20000 && !bad; i++)
    {
        CONTEXT ctx = { .ContextFlags = CONTEXT_FULL };
        double t0 = now_ns(), d;
        if (SuspendThread( t ) == (DWORD)-1 || !GetThreadContext( t, &ctx )) bad = FAIL( "round %d: error %lu", i, GetLastError() );
        else if (!ctx.Rip || !ctx.Rsp) bad = FAIL( "round %d: rip %llx rsp %llx", i, ctx.Rip, ctx.Rsp );
        ResumeThread( t );
        if ((d = now_ns() - t0) > slow) slow = d;
    }
    stop_flag = 1;
    WaitForSingleObject( t, INFINITE );
    printf( "slowest round %.1f ms\n", slow / 1e6 );
    return bad;
}

/* exit with threads still in such a loop: only the caller's time limit can fail this */
static int case_exit(void)
{
    for (int i = 0; i < 8; i++) CreateThread( NULL, 0, spin_thread, NULL, 0, NULL );
    while (ready < 8) Sleep( 0 );
    if (broken) Sleep( INFINITE );
    printf( "ok\n" );
    fflush( stdout );
    ExitProcess( 0 );
}

static DWORD WINAPI short_thread( void *arg )
{
    volatile double x = (ULONG_PTR)arg;
    for (int i = 0; i < 100; i++) x = x * 1.0001 + 1;
    InterlockedIncrement( &ready );
    return 0;
}

static int case_churn(void)
{
    enum { ROUNDS = 150, N = 24 };
    for (int i = 0; i < ROUNDS; i++)
    {
        HANDLE t[N];
        for (int j = 0; j < N; j++) if (!(t[j] = CreateThread( NULL, 0, short_thread, (void *)(ULONG_PTR)j, 0, NULL )))
            return FAIL( "CreateThread %lu in round %d", GetLastError(), i );
        WaitForMultipleObjects( N, t, TRUE, INFINITE );
        for (int j = 0; j < N; j++) CloseHandle( t[j] );
    }
    return ready == ROUNDS * N - broken ? 0 : FAIL( "%ld of %d threads ran", ready, ROUNDS * N );
}

/* x86 store order: a reader that sees the flag sees the data written before it */
static struct { volatile uint64_t data; char pad[120]; volatile uint64_t flag; char pad2[120]; } mp[64];

static DWORD WINAPI order_writer( void *arg )
{
    (void)arg;
    for (uint64_t n = 1; !stop_flag; n++)
        for (unsigned int i = 0; i < ARRAY(mp); i++)
        {
            if (broken) { mp[i].flag = n; mp[i].data = n; }
            else { mp[i].data = n; mp[i].flag = n; }
        }
    return 0;
}

static int case_order(void)
{
    uint64_t wrong = 0, moved = 0, last[ARRAY(mp)] = { 0 };
    HANDLE t = CreateThread( NULL, 0, order_writer, NULL, 0, NULL );
    double end = now_ns() + 3e9;
    while (now_ns() < end)
        for (int k = 0; k < 200; k++)
            for (unsigned int i = ARRAY(mp); i--;)
            {
                uint64_t f = mp[i].flag, d = mp[i].data;
                if (d < f) wrong++;
                if (f != last[i]) { moved++; last[i] = f; }
            }
    stop_flag = 1;
    WaitForSingleObject( t, INFINITE );
    printf( "%llu new values seen\n", (unsigned long long)moved );
    if (moved < 1000) return FAIL( "the two threads hardly met" );
    return wrong ? FAIL( "%llu reads saw the flag without the data", (unsigned long long)wrong ) : 0;
}

/* locked adds whose operand crosses a 16 byte, a cache line and a page boundary */
static unsigned char *split_mem;
static const unsigned int split_at[] = { 0, 13, 61, 4093 };
static int split_adds = 100000;   /* XLATE_SPLIT: fewer where the host slows split locks down (Linux on x86) */

static DWORD WINAPI split_thread( void *arg )
{
    (void)arg;
    for (int i = 0; i < split_adds; i++)
        for (unsigned int j = 0; j < ARRAY(split_at); j++)
        {
            uint32_t *p = (uint32_t *)(split_mem + split_at[j]);
            if (broken) asm volatile( "addl $1, %0" : "+m" (*p) :: "cc" );
            else asm volatile( "lock addl $1, %0" : "+m" (*p) :: "cc" );
        }
    return 0;
}

static int case_split(void)
{
    HANDLE t[4];
    if (getenv( "XLATE_SPLIT" )) split_adds = atoi( getenv( "XLATE_SPLIT" ) );
    split_mem = VirtualAlloc( NULL, 0x2000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE );
    for (unsigned int i = 0; i < ARRAY(t); i++) t[i] = CreateThread( NULL, 0, split_thread, NULL, 0, NULL );
    WaitForMultipleObjects( ARRAY(t), t, TRUE, INFINITE );
    for (unsigned int j = 0; j < ARRAY(split_at); j++)
    {
        uint32_t got;
        memcpy( &got, split_mem + split_at[j], 4 );
        if (got != split_adds * ARRAY(t)) return FAIL( "offset %u: %u adds of %u", split_at[j], got, (unsigned)(split_adds * ARRAY(t)) );
    }
    return 0;
}

/* ---- numbers: results that differ between translators are visible to a game ---- */

static int case_math(void)
{
    static const struct { const char *name; float in; int want; } cvt[] =
        { { "2^31", 2147483648.0f, INT_MIN }, { "nan", __builtin_nanf( "" ), INT_MIN }, { "-1.5", -1.5f, -1 } };
    volatile float zero = 0, one = 1, tiny = 1e-39f;
    volatile double big = 1e300;
    unsigned int csr = _mm_getcsr(), bits;
    float f;
    long double ld;
    uint64_t q, r;

    for (unsigned int i = 0; i < ARRAY(cvt); i++)
    {
        volatile float v = cvt[i].in;
        int got = _mm_cvttss_si32( _mm_set_ss( v ) );
        if (got != cvt[i].want + broken) return FAIL( "cvttss2si %s: %x", cvt[i].name, got );
    }
    /* minss returns its second operand when one is not a number, and for two zeros */
    f = _mm_cvtss_f32( _mm_min_ss( _mm_set_ss( zero / zero ), _mm_set_ss( one ) ) );
    if (f != 1) return FAIL( "minss nan, 1: %f", f );
    f = _mm_cvtss_f32( _mm_min_ss( _mm_set_ss( zero ), _mm_set_ss( -zero ) ) );
    memcpy( &bits, &f, 4 );
    if (bits != 0x80000000) return FAIL( "minss 0, -0: %08x", bits );
    f = zero / zero;   /* x86 makes a negative quiet nan */
    memcpy( &bits, &f, 4 );
    if (bits != 0xffc00000) return FAIL( "0/0: %08x", bits );
    /* flush to zero, denormals are zero */
    f = tiny * one;
    if (f == 0) return FAIL( "a denormal was flushed by default" );
    _mm_setcsr( csr | 0x8040 );
    f = tiny * one;
    _mm_setcsr( csr );
    if (f != 0) return FAIL( "a denormal survived FTZ and DAZ" );
    /* rounding mode */
    _mm_setcsr( (csr & ~0x6000) | 0x4000 );
    bits = _mm_cvtss_si32( _mm_set_ss( one * 1.25f ) );
    _mm_setcsr( csr );
    if (bits != 2) return FAIL( "round up 1.25: %u", bits );
    ld = (long double)big * 1e300 / 1e300;   /* past a double's range, inside x87's */
    if ((double)ld != big) return FAIL( "x87 range: %g", (double)ld );
    asm( "divq %4" : "=a" (q), "=d" (r) : "a" (0ull), "d" (1ull), "r" (3ull) : "cc" );   /* 2^64 / 3 */
    if (q != 0x5555555555555555ull || r != 1) return FAIL( "128 by 64 divide: %llx %llx", (unsigned long long)q, (unsigned long long)r );
    return 0;
}

static int case_cpu(void)
{
    int regs[4];
    char brand[49] = { 0 };
    SYSTEM_INFO si;
#define HAS(x) if (__builtin_cpu_supports( x )) printf( " %s", x )
    for (int i = 0; i < 3; i++)
    {
        __asm__( "cpuid" : "=a" (regs[0]), "=b" (regs[1]), "=c" (regs[2]), "=d" (regs[3]) : "a" (0x80000002 + i), "c" (0) );
        memcpy( brand + 16 * i, regs, 16 );
    }
    GetSystemInfo( &si );
    printf( "cpu \"%s\" %lu processors:", brand, si.dwNumberOfProcessors );
    HAS( "sse3" ); HAS( "ssse3" ); HAS( "sse4.1" ); HAS( "sse4.2" ); HAS( "popcnt" ); HAS( "aes" ); HAS( "pclmul" );
    HAS( "avx" ); HAS( "avx2" ); HAS( "fma" ); HAS( "bmi" ); HAS( "bmi2" ); HAS( "avx512f" );
    printf( "\n" );
    return 0;
}

/* ---- new code: many functions translated for the first time, each result checked ---- */

#define FN_BYTES 512
#define FN_STEPS 12
static uint32_t rng = 0x2545f491;
static uint32_t next_random(void) { rng ^= rng << 13; rng ^= rng >> 17; return rng ^= rng << 5; }

/* writes one function and returns what it must compute */
static uint32_t make_function( unsigned char *p )
{
    uint32_t v = next_random();
#define PUT(...) do { static const unsigned char b[] = { __VA_ARGS__ }; memcpy( p, b, sizeof(b) ); p += sizeof(b); } while (0)
#define PUT32(x) do { uint32_t c = (x); memcpy( p, &c, 4 ); p += 4; } while (0)
    PUT( 0xb8 ); PUT32( v );                                            /* mov eax, v */
    for (int i = 0; i < FN_STEPS; i++)
    {
        uint32_t a = next_random(), m = next_random() | 1, x = next_random();
        PUT( 0x05 ); PUT32( a ); v += a;                                /* add eax, a */
        PUT( 0x69, 0xc0 ); PUT32( m ); v *= m;                          /* imul eax, eax, m */
        PUT( 0x89, 0xc1, 0xc1, 0xe9, 0x05, 0x31, 0xc8 ); v ^= v >> 5;   /* mov ecx,eax; shr ecx,5; xor eax,ecx */
        PUT( 0x35 ); PUT32( x ); v ^= x;                                /* xor eax, x */
        PUT( 0x85, 0xc0, 0x79, 0x02, 0xf7, 0xd8 ); if ((int32_t)v < 0) v = -v;   /* test eax,eax; jns +2; neg eax */
    }
    PUT( 0xc3 );
    return v;
}

/* fills <n> functions, runs each <calls> times; returns ns for the runs, or a negative number for a wrong result */
static double new_code( unsigned char *base, unsigned int n, unsigned int calls )
{
    uint32_t *want = malloc( n * sizeof(*want) );
    int wrong = 0;
    double t;
    for (unsigned int i = 0; i < n; i++) want[i] = make_function( base + i * FN_BYTES );
    FlushInstructionCache( GetCurrentProcess(), base, (SIZE_T)n * FN_BYTES );
    if (broken) want[n / 2] ^= 1;
    t = now_ns();
    for (unsigned int c = 0; c < calls; c++)
        for (unsigned int i = 0; i < n; i++) wrong += ((code_fn)(base + i * FN_BYTES))() != want[i];
    t = now_ns() - t;
    free( want );
    return wrong ? -wrong : t;
}

static int case_newcode(void)
{
    unsigned char *p = rwx( 4096 * FN_BYTES );
    for (int i = 0; i < 5; i++) if (new_code( p, 4096, 3 ) < 0) return FAIL( "a wrong result in round %d", i );
    return 0;
}

/* ---- speed ---- */

static float vec_a[1024] __attribute__((aligned(32))), vec_b[1024] __attribute__((aligned(32)));
static unsigned char copy_from[1 << 20], copy_to[1 << 20];
static HANDLE ev[2];

static NOINLINE uint64_t work_int( uint64_t n )
{
    uint64_t h = 1469598103934665603ull;
    for (uint64_t i = 0; i < n; i++) { h ^= i & 0xff; h *= 1099511628211ull; h ^= h >> 29; }
    return h;
}
static NOINLINE uint64_t work_branch( uint64_t n )
{
    uint32_t x = 12345; uint64_t c = 0;
    for (uint64_t i = 0; i < n; i++) { x = x * 1664525 + 1013904223; if (x & 0x40000000) c += x & 7; else c ^= x >> 9; asm volatile( "" : "+r" (c) ); }
    return c;
}
static uint64_t f0( uint64_t x ) { return x + 1; }
static uint64_t f1( uint64_t x ) { return x ^ 3; }
static uint64_t f2( uint64_t x ) { return x * 5; }
static uint64_t f3( uint64_t x ) { return x - 7; }
static uint64_t (*volatile table[4])( uint64_t ) = { f0, f1, f2, f3 };
static NOINLINE uint64_t work_call( uint64_t n )
{
    uint64_t v = 1;
    for (uint64_t i = 0; i < n; i++) v = table[(v >> 3) & 3]( v );
    return v;
}
static NOINLINE uint64_t work_sse( uint64_t n )
{
    __m128 k = _mm_set1_ps( 0.999f ), s = _mm_setzero_ps();
    for (uint64_t r = 0; r < n; r++)
        for (int i = 0; i < 1024; i += 4)
        {
            __m128 a = _mm_load_ps( vec_a + i ), b = _mm_load_ps( vec_b + i );
            a = _mm_add_ps( _mm_mul_ps( a, k ), _mm_shuffle_ps( b, b, 0x1b ) );
            s = _mm_add_ps( s, _mm_min_ps( a, b ) );
        }
    return _mm_cvttss_si32( s );
}
__attribute__((target("avx2,fma"))) static NOINLINE uint64_t work_avx( uint64_t n )
{
    __m256 k = _mm256_set1_ps( 0.999f ), s = _mm256_setzero_ps();
    for (uint64_t r = 0; r < n; r++)
        for (int i = 0; i < 1024; i += 8)
        {
            __m256 a = _mm256_load_ps( vec_a + i ), b = _mm256_load_ps( vec_b + i );
            a = _mm256_fmadd_ps( a, k, _mm256_permute_ps( b, 0x1b ) );
            s = _mm256_add_ps( s, _mm256_min_ps( a, b ) );
        }
    return _mm_cvttss_si32( _mm256_castps256_ps128( s ) );
}
static NOINLINE uint64_t work_x87( uint64_t n )
{
    long double x = 1;
    for (uint64_t i = 0; i < n; i++) x = x * 1.0000001L + 0.5L;
    return (uint64_t)x;
}
static NOINLINE uint64_t work_copy( uint64_t n )
{
    for (uint64_t i = 0; i < n; i++)
    {
        void *d = copy_to; const void *s = copy_from; SIZE_T c = sizeof(copy_to);
        asm volatile( "rep movsb" : "+D" (d), "+S" (s), "+c" (c) :: "memory" );
    }
    return copy_to[5];
}
static NOINLINE uint64_t work_lock( uint64_t n )
{
    static volatile LONG v;
    for (uint64_t i = 0; i < n; i++) InterlockedIncrement( &v );
    return v;
}
static NOINLINE uint64_t work_chase( uint64_t n )   /* loads and stores through memory: where ordering costs show */
{
    static volatile uint64_t m[256];
    for (uint64_t i = 0; i < n; i++) m[(i * 7) & 255] = m[(i * 13) & 255] + i;
    return m[9];
}
static NOINLINE uint64_t work_api( uint64_t n ) { uint64_t v = 0; while (n--) v += GetTickCount64(); return v; }
static NOINLINE uint64_t work_cs( uint64_t n )
{
    static CRITICAL_SECTION cs;
    if (!cs.DebugInfo && !cs.SpinCount) InitializeCriticalSectionAndSpinCount( &cs, 100 );
    while (n--) { EnterCriticalSection( &cs ); sink++; LeaveCriticalSection( &cs ); }
    return 0;
}
static NOINLINE uint64_t work_heap( uint64_t n )
{
    while (n--) { char *p = HeapAlloc( GetProcessHeap(), 0, 64 + (n & 255) ); p[0] = 1; HeapFree( GetProcessHeap(), 0, p ); }
    return 0;
}
static NOINLINE uint64_t work_query( uint64_t n )
{
    MEMORY_BASIC_INFORMATION mbi;
    while (n--) VirtualQuery( copy_to, &mbi, sizeof(mbi) );
    return mbi.State;
}
static NOINLINE uint64_t work_event( uint64_t n ) { while (n--) { SetEvent( ev[0] ); WaitForSingleObject( ev[0], INFINITE ); } return 0; }
static NOINLINE uint64_t work_protect( uint64_t n )
{
    static unsigned char *p;
    DWORD old;
    if (!p) p = VirtualAlloc( NULL, 0x1000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE );
    while (n--) { VirtualProtect( p, 0x1000, PAGE_READONLY, &old ); VirtualProtect( p, 0x1000, PAGE_READWRITE, &old ); }
    return old;
}
static LONG CALLBACK count_handler( EXCEPTION_POINTERS *ptrs )
{
    return ptrs->ExceptionRecord->ExceptionCode == 0xe0001234 ? EXCEPTION_CONTINUE_EXECUTION : EXCEPTION_CONTINUE_SEARCH;
}
static NOINLINE uint64_t work_raise( uint64_t n ) { while (n--) RaiseException( 0xe0001234, 0, 0, NULL ); return 0; }

static HANDLE go[8], done[8];
static uint64_t (*volatile many_fn)( uint64_t );
static volatile uint64_t many_n;
static DWORD WINAPI many_thread( void *arg )
{
    int i = (int)(ULONG_PTR)arg;
    for (;;) { WaitForSingleObject( go[i], INFINITE ); sink += many_fn( many_n ); SetEvent( done[i] ); }
}
static uint64_t protect_own( uint64_t n )   /* each thread on a page of its own */
{
    unsigned char *p = VirtualAlloc( NULL, 0x1000, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE );
    DWORD old = 0;
    while (n--) { VirtualProtect( p, 0x1000, PAGE_READONLY, &old ); VirtualProtect( p, 0x1000, PAGE_READWRITE, &old ); }
    VirtualFree( p, 0, MEM_RELEASE );
    return old;
}
static uint64_t on_eight( uint64_t (*fn)( uint64_t ), uint64_t n )
{
    many_fn = fn; many_n = n;
    for (int i = 0; i < 8; i++) SetEvent( go[i] );
    WaitForMultipleObjects( 8, done, TRUE, INFINITE );
    return 0;
}
static uint64_t work_protect8( uint64_t n ) { return on_eight( protect_own, n ); }
static uint64_t work_int8( uint64_t n ) { return on_eight( work_int, n ); }

static int cmp_double( const void *a, const void *b ) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
static void report( const char *name, double *v, int n, const char *unit )
{
    qsort( v, n, sizeof(*v), cmp_double );
    printf( "speed %-12s %10.3f %10.3f %s\n", name, v[n / 2], v[0], unit );
    fflush( stdout );
}

static int case_speed( double ms )
{
    static const struct { const char *name; uint64_t (*fn)( uint64_t ); double per; const char *unit; } t[] =
    {
        { "int", work_int, 1, "ns/step" },             { "branch", work_branch, 1, "ns/step" },
        { "call", work_call, 1, "ns/call" },           { "sse", work_sse, 1024, "ns/kfloat" },
        { "avx2", work_avx, 1024, "ns/kfloat" },       { "x87", work_x87, 1, "ns/step" },
        { "copy", work_copy, 1, "ns/MiB" },            { "loadstore", work_chase, 1, "ns/step" },
        { "lock", work_lock, 1, "ns/op" },             { "critsec", work_cs, 1, "ns/pair" },
        { "api", work_api, 1, "ns/call" },             { "heap", work_heap, 1, "ns/pair" },
        { "query", work_query, 1, "ns/call" },         { "event", work_event, 1, "ns/pair" },
        { "protect", work_protect, 1, "ns/pair" },     { "protect8", work_protect8, 1, "ns/pair" },
        { "int8", work_int8, 1, "ns/step" },           { "raise", work_raise, 1, "ns/call" },
    };
    enum { REPS = 5, FNS = 2000 };
    double v[REPS], w[REPS];
    unsigned char *code;

    for (int i = 0; i < 1024; i++) { vec_a[i] = i * 0.25f; vec_b[i] = 1000 - i; }
    memset( copy_from, 7, sizeof(copy_from) );
    ev[0] = CreateEventA( NULL, FALSE, FALSE, NULL );
    for (int i = 0; i < 8; i++)
    {
        go[i] = CreateEventA( NULL, FALSE, FALSE, NULL );
        done[i] = CreateEventA( NULL, FALSE, FALSE, NULL );
        CreateThread( NULL, 0, many_thread, (void *)(ULONG_PTR)i, 0, NULL );
    }
    AddVectoredExceptionHandler( 1, count_handler );

    for (unsigned int i = 0; i < ARRAY(t); i++)
    {
        uint64_t n = 1;
        double d = 0;
        if (t[i].fn == work_avx && !(__builtin_cpu_supports( "avx2" ) && __builtin_cpu_supports( "fma" )))
        { printf( "speed %-12s none\n", t[i].name ); continue; }
        /* find a count that takes about <ms>, which also warms the code up */
        while (n < 1ull << 40) { d = now_ns(); sink += t[i].fn( n ); d = now_ns() - d; if (d > ms * 1e6 / 4) break; n *= 2; }
        /* one slow start of a thread can end that loop far too early: go on until a sample is long enough */
        for (int k = 0; k < 8 && d < ms * 7e5 + (k ? 0 : 1e18); k++)
        {
            n = n * (ms * 1e6 / d) + 1;
            d = now_ns(); sink += t[i].fn( n ); d = now_ns() - d;
        }
        for (int r = 0; r < REPS; r++) { d = now_ns(); sink += t[i].fn( n ); v[r] = (now_ns() - d) / n; }
        report( t[i].name, v, REPS, t[i].unit );
    }
    /* the first run of new code (translation), then the same code again (where it ends up) */
    code = rwx( FNS * FN_BYTES * REPS );
    for (int r = 0; r < REPS; r++)
    {
        double first = new_code( code + r * FNS * FN_BYTES, FNS, 1 ), again;
        if (first < 0) return FAIL( "new code: a wrong result" );
        v[r] = first / FNS;
        again = now_ns();
        for (int c = 0; c < 20; c++) for (int i = 0; i < FNS; i++) sink += ((code_fn)(code + r * FNS * FN_BYTES + i * FN_BYTES))();
        w[r] = (now_ns() - again) / (20.0 * FNS);
    }
    report( "newcode", v, REPS, "ns/function" );
    report( "manycode", w, REPS, "ns/call" );
    return 0;
}

int main( int argc, char **argv )
{
    static const struct { const char *name; int (*fn)(void); int can_break; } cases[] =
    {
        { "who", case_who, 0 }, { "cpu", case_cpu, 0 }, { "unwind", case_unwind, 1 }, { "resume", case_resume, 1 },
        { "smc", case_smc, 1 }, { "smcprot", case_smcprot, 1 }, { "dualmap", case_dualmap, 1 }, { "reuse", case_reuse, 1 },
        { "newcode", case_newcode, 1 }, { "datamap", case_datamap, 0 }, { "suspend", case_suspend, 0 },
        { "churn", case_churn, 1 }, { "exit", case_exit, 1 }, { "order", case_order, 1 }, { "split", case_split, 1 },
        { "math", case_math, 1 },
    };
    const char *name = argc > 1 ? argv[1] : "";

    if (!strcmp( name, "speed" )) return case_speed( argc > 2 ? atof( argv[2] ) : 40 );
    broken = argc > 2 && !strcmp( argv[2], "break" );
    for (unsigned int i = 0; i < ARRAY(cases); i++)
        if (!strcmp( name, cases[i].name ))
        {
            int bad;
            if (broken && !cases[i].can_break) { printf( "%s has no break form\n", name ); return 2; }
            bad = cases[i].fn();
            if (!bad) printf( "ok\n" );
            fflush( stdout );
            return bad;
        }
    printf( "usage: arm64-xlate who | speed [ms] | <case> [break]; cases:" );
    for (unsigned int i = 0; i < ARRAY(cases); i++) printf( " %s", cases[i].name );
    printf( "\n" );
    return 2;
}
