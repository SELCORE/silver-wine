/* arm64-waitio.c: six small things that went wrong around waits and reads, one case each. Every case fails on a Wine
 * without its fix (patches/arm64/upstream/wine 0011-0015):
 *   recv    an overlapped WSARecv() that has to wait, its buffer is write-watched and the watch is reset before the data
 *           comes: all bytes have to arrive, before 0012 the first of them were gone. (A recv() that does not wait never
 *           failed: Wine touches the whole buffer first)
 *   scatter ReadFileScatter() into such pages: before 0012 it read nothing
 *   reply   a registry value read into such a page with NtQueryValueKey, which has the wineserver write to it
 *           directly: before 0011 the thread ended
 *   cancel  CancelIo() with an APC on the cancelled read: the call has to return without running the APC, and the next
 *           alertable wait has to run it
 *   pool    RegisterWaitForSingleObject, removed while the wait thread is stopped, then the object is signaled: the
 *           signal must stay for the next wait. A few may be lost (also on Windows), not most of them
 *   mutex   a process whose threads take and release named mutexes is terminated: each mutex has to be free after it
 * The pool and mutex cases follow tests athei wrote for Wine (athei/wine cd6d1973 dlls/ntdll/tests/threadpool.c and
 * 56b5c325 dlls/kernel32/tests/sync.c), so this file is lgpl-2.1-or-later too.
 * Usage: waitio.exe [case ...]; without one, all. Exit 0 only when every case passed.
 * Build: x86_64-, i686- or aarch64-w64-mingw32-clang -O2 arm64-waitio.c -lws2_32 -ladvapi32 -lntdll */
#include <winsock2.h>
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
#include <string.h>

#define WATCHED 0x20000
#define HOST_PAGE 0x4000    /* the larger of the two sizes macOS can give a process (4 or 16 KB): the edge is right for both */

/* winternl.h leaves these out */
typedef struct { ULONG TitleIndex, Type, DataLength; UCHAR Data[1]; } KEY_VALUE_PARTIAL_INFORMATION;
enum { KeyValuePartialInformation = 2 };
NTSTATUS NTAPI NtQueryValueKey(HANDLE, const UNICODE_STRING *, int, void *, DWORD, DWORD *);

static int failed;
static void result(const char *name, int ok, const char *text, unsigned long got)
{
    printf("%s %s: %s %lu\n", ok ? "PASS" : "FAIL", name, text, got);
    fflush(stdout);
    if (!ok) failed++;
}

/* memory with a write watch whose first host page was written since the reset and the others not */
static char *watched_memory(void)
{
    char *p = VirtualAlloc(NULL, WATCHED, MEM_RESERVE | MEM_COMMIT | MEM_WRITE_WATCH, PAGE_READWRITE);

    if (!p) return NULL;
    memset(p, 1, WATCHED);
    ResetWriteWatch(p, WATCHED);
    memset(p, 2, HOST_PAGE);
    return p;
}

static void fill(char *p, int n) { while (n--) p[n] = (char)(n * 7 + n / 256); }
static int right(const char *p, int n) { while (n--) if (p[n] != (char)(n * 7 + n / 256)) return 0; return 1; }

enum { LEN = 8192 };
enum { BIG = 2 * HOST_PAGE };   /* macOS only loses the data of socket reads from 16 KB up */

static void test_recv(void)
{
    struct sockaddr_in addr = { .sin_family = AF_INET };
    int len = sizeof(addr), ret;
    DWORD timeout = 3000, got = 0, flags = 0;
    static char data[BIG];
    SOCKET l, a, b;
    WSADATA wsa;
    char *mem = watched_memory(), *buf = mem + HOST_PAGE - 4096;
    WSABUF wbuf = { BIG, buf };
    WSAOVERLAPPED ov = { .hEvent = CreateEventA(NULL, TRUE, FALSE, NULL) };

    WSAStartup(0x202, &wsa);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    l = socket(AF_INET, SOCK_STREAM, 0);
    a = socket(AF_INET, SOCK_STREAM, 0);
    if (!mem || bind(l, (void *)&addr, sizeof(addr)) || listen(l, 1) || getsockname(l, (void *)&addr, &len) ||
        connect(a, (void *)&addr, sizeof(addr)) || (b = accept(l, NULL, NULL)) == INVALID_SOCKET ||
        !WSARecv(b, &wbuf, 1, NULL, &flags, &ov, NULL) || WSAGetLastError() != WSA_IO_PENDING)
    {
        result("recv", 0, "could not set up, error", WSAGetLastError());
        return;
    }
    ResetWriteWatch(mem, WATCHED);  /* the call itself has touched every page */
    memset(mem, 2, HOST_PAGE);
    fill(data, BIG);
    send(a, data, BIG, 0);
    if (WaitForSingleObject(ov.hEvent, timeout)) CancelIo((HANDLE)b);
    WSAGetOverlappedResult(b, &ov, &got, TRUE, &flags);
    setsockopt(b, SOL_SOCKET, SO_RCVTIMEO, (void *)&timeout, sizeof(timeout));
    while (got && got < BIG && (ret = recv(b, buf + got, BIG - got, 0)) > 0) got += ret;
    result("recv", got == BIG && right(buf, BIG), got == BIG ? "bytes" : "only this many bytes came:", got);
    closesocket(a); closesocket(b); closesocket(l);
    CloseHandle(ov.hEvent);
    VirtualFree(mem, 0, MEM_RELEASE);
}

static void test_scatter(void)
{
    char *mem = watched_memory(), *buf = mem + HOST_PAGE;
    FILE_SEGMENT_ELEMENT seg[LEN / 4096 + 1] = {{0}};
    OVERLAPPED ov = { .hEvent = CreateEventA(NULL, TRUE, FALSE, NULL) };
    char name[MAX_PATH], dir[MAX_PATH];
    static char data[LEN];
    DWORD n = 0, got = 0, err;
    HANDLE f;
    int i, ok;

    GetTempPathA(sizeof(dir), dir);
    GetTempFileNameA(dir, "wio", 0, name);
    f = CreateFileA(name, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    fill(data, LEN);
    ok = WriteFile(f, data, LEN, &n, NULL);
    CloseHandle(f);
    f = CreateFileA(name, GENERIC_READ, 0, NULL, OPEN_EXISTING,
                    FILE_FLAG_OVERLAPPED | FILE_FLAG_NO_BUFFERING | FILE_FLAG_DELETE_ON_CLOSE, NULL);
    if (!mem || !ok || f == INVALID_HANDLE_VALUE)
    {
        result("scatter", 0, "could not set up, error", GetLastError());
        return;
    }
    for (i = 0; i < LEN / 4096; i++) seg[i].Buffer = PtrToPtr64(buf + i * 4096);
    err = ReadFileScatter(f, seg, LEN, NULL, &ov) ? 0 : GetLastError();
    if (!err || err == ERROR_IO_PENDING) GetOverlappedResult(f, &ov, &got, TRUE);
    result("scatter", got == LEN && right(buf, LEN), got == LEN ? "bytes" : "only this many bytes came:", got);
    CloseHandle(f);
    CloseHandle(ov.hEvent);
    VirtualFree(mem, 0, MEM_RELEASE);
}

static DWORD WINAPI reply_thread(void *arg)
{
    UNICODE_STRING name;
    ULONG size = 0;
    NTSTATUS status;

    RtlInitUnicodeString(&name, L"v");
    status = NtQueryValueKey(((void **)arg)[0], &name, KeyValuePartialInformation, ((void **)arg)[1],
                             FIELD_OFFSET(KEY_VALUE_PARTIAL_INFORMATION, Data[LEN]), &size);
    return status ? (DWORD)status : 1;
}

static void test_reply(void)
{
    char *mem = watched_memory();
    KEY_VALUE_PARTIAL_INFORMATION *info;
    static char data[LEN];
    void *arg[2];
    HANDLE thread;
    DWORD code = 0;
    HKEY key;

    fill(data, LEN);
    if (!mem || RegCreateKeyExA(HKEY_CURRENT_USER, "Software\\waitio-test", 0, NULL, REG_OPTION_VOLATILE, KEY_ALL_ACCESS, NULL, &key, NULL) ||
        RegSetValueExA(key, "v", 0, REG_BINARY, (BYTE *)data, LEN))
    {
        result("reply", 0, "could not set up, error", GetLastError());
        return;
    }
    arg[0] = key;
    arg[1] = info = (void *)(mem + HOST_PAGE - LEN / 2);
    thread = CreateThread(NULL, 0, reply_thread, arg, 0, NULL);
    if (WaitForSingleObject(thread, 5000)) code = ~0u;
    else GetExitCodeThread(thread, &code);
    result("reply", code == 1 && info->DataLength == LEN && right((char *)info->Data, LEN), "the thread that asked ended with (1 is right)", code);
    RegCloseKey(key);
    RegDeleteKeyA(HKEY_CURRENT_USER, "Software\\waitio-test");
}

static volatile LONG apcs;
static DWORD apc_error;
static void CALLBACK cancelled(DWORD error, DWORD size, OVERLAPPED *ov)
{
    (void)size; (void)ov;
    apc_error = error;
    InterlockedIncrement(&apcs);
}

static void test_cancel(void)
{
    static const char name[] = "\\\\.\\pipe\\waitio-test";
    HANDLE server = CreateNamedPipeA(name, PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED, PIPE_TYPE_BYTE, 1, 4096, 4096, 0, NULL);
    HANDLE client = CreateFileA(name, GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    int i, inside = 0, after = 0, rounds = 200;
    static char buf[16];

    if (server == INVALID_HANDLE_VALUE || client == INVALID_HANDLE_VALUE) { result("cancel", 0, "could not set up, error", GetLastError()); return; }
    for (i = 0; i < rounds; i++)
    {
        OVERLAPPED ov = { 0 };

        apcs = 0;
        if (!ReadFileEx(server, buf, sizeof(buf), &ov, cancelled)) break;
        CancelIo(server);
        if (apcs) inside++;
        while (!apcs && SleepEx(1000, TRUE) == WAIT_IO_COMPLETION) ;
        if (apcs == 1 && apc_error == ERROR_OPERATION_ABORTED) after++;
    }
    result("cancel", !inside && after == rounds, inside ? "APCs that ran inside CancelIo:" : "cancelled reads whose APC came once:", inside ? inside : after);
    CloseHandle(client); CloseHandle(server);
}

struct pool { HANDLE wait, semaphore, done; DWORD tid; };
static void CALLBACK pool_done(void *arg, BOOLEAN timeout)
{
    struct pool *p = arg;
    (void)timeout;
    p->tid = GetCurrentThreadId();
    ReleaseSemaphore(p->done, 1, NULL);
}
static void CALLBACK pool_removed(void *arg, BOOLEAN timeout) { (void)arg; (void)timeout; }
static DWORD WINAPI pool_remove(void *arg)
{
    struct pool *p = arg;
    UnregisterWait(p->wait);
    ReleaseSemaphore(p->semaphore, 1, NULL);
    return 0;
}

static void test_pool(void)
{
    struct pool p = { 0 };
    HANDLE event = CreateEventA(NULL, FALSE, FALSE, NULL), wait, thread, helper;
    int i, lost = 0, late = 0, rounds = 20;

    p.semaphore = CreateSemaphoreA(NULL, 0, 1, NULL);
    p.done = CreateSemaphoreA(NULL, 0, 1, NULL);
    RegisterWaitForSingleObject(&wait, event, pool_done, &p, INFINITE, WT_EXECUTEINWAITTHREAD);
    SetEvent(event);
    if (WaitForSingleObject(p.done, 5000) || !(thread = OpenThread(THREAD_SUSPEND_RESUME, FALSE, p.tid)))
    {
        result("pool", 0, "could not set up, error", GetLastError());
        return;
    }
    for (i = 0; i < rounds; i++)
    {
        RegisterWaitForSingleObject(&p.wait, p.semaphore, pool_removed, NULL, INFINITE, WT_EXECUTEINWAITTHREAD);
        Sleep(20);      /* the wait thread sleeps on the list by then */
        SuspendThread(thread);
        helper = CreateThread(NULL, 0, pool_remove, &p, 0, NULL);
        WaitForSingleObject(helper, 1000);
        ResumeThread(thread);
        WaitForSingleObject(helper, INFINITE);
        CloseHandle(helper);
        SetEvent(event);
        if (WaitForSingleObject(p.done, 5000)) late++;
        if (WaitForSingleObject(p.semaphore, 0)) lost++;
    }
    result("pool", lost <= rounds / 4 && !late, late ? "waits that never came:" : "of 20 signals, lost to a removed wait:", late ? late : lost);
}

enum { OWNERS = 4 };
static HANDLE owner_mutex(int i)
{
    char name[32];
    sprintf(name, "waitio-owner-%d", i);
    return CreateMutexA(NULL, FALSE, name);
}
static DWORD WINAPI owner(void *mutex)
{
    for (;;)
    {
        volatile int i;
        WaitForSingleObject(mutex, INFINITE);
        for (i = 0; i < 200; i++) ;
        ReleaseMutex(mutex);
    }
}
static void run_owners(void)
{
    HANDLE ready = OpenEventA(EVENT_MODIFY_STATE, FALSE, "waitio-ready");
    int i;
    for (i = 1; i < OWNERS; i++) CreateThread(NULL, 0, owner, owner_mutex(i), 0, NULL);
    SetEvent(ready);
    owner(owner_mutex(0));
}

static void test_mutex(const char *self)
{
    HANDLE ready = CreateEventA(NULL, FALSE, FALSE, "waitio-ready"), m[OWNERS];
    STARTUPINFOA si = { .cb = sizeof(si) };
    int i, round, rounds = 60, stuck = 0, abandoned = 0;
    PROCESS_INFORMATION pi;
    char cmd[MAX_PATH + 16];

    for (i = 0; i < OWNERS; i++) m[i] = owner_mutex(i);
    sprintf(cmd, "\"%s\" owners", self);
    for (round = 0; round < rounds && !stuck; round++)
    {
        if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi) || WaitForSingleObject(ready, 20000))
        {
            result("mutex", 0, "could not start the owners, error", GetLastError());
            return;
        }
        Sleep(1 + round % 5);
        TerminateProcess(pi.hProcess, 0);
        WaitForSingleObject(pi.hProcess, 10000);
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        for (i = 0; i < OWNERS; i++)
        {
            DWORD ret = WaitForSingleObject(m[i], 1000);
            if (ret == WAIT_TIMEOUT) stuck++;
            else ReleaseMutex(m[i]);
            if (ret == WAIT_ABANDONED) abandoned++;
        }
    }
    /* a run in which no kill met an owner has tested nothing */
    if (stuck) result("mutex", 0, "a dead process kept a mutex after kill", round);
    else result("mutex", abandoned > 0, "mutexes given up by a kill:", abandoned);
}

int main(int argc, char **argv)
{
    static const char *const all[] = { "recv", "scatter", "reply", "cancel", "pool", "mutex" };
    char self[MAX_PATH];
    int i, j, n = argc > 1 ? argc - 1 : (int)ARRAYSIZE(all);

    if (argc > 1 && !strcmp(argv[1], "owners")) run_owners();
    GetModuleFileNameA(NULL, self, sizeof(self));
    for (i = 0; i < n; i++)
    {
        const char *c = argc > 1 ? argv[i + 1] : all[i];

        for (j = 0; j < (int)ARRAYSIZE(all) && strcmp(c, all[j]); j++) ;
        switch (j)
        {
        case 0: test_recv(); break;
        case 1: test_scatter(); break;
        case 2: test_reply(); break;
        case 3: test_cancel(); break;
        case 4: test_pool(); break;
        case 5: test_mutex(self); break;
        default: printf("FAIL no case %s\n", c); failed++;
        }
    }
    printf(failed ? "waitio: %d of %d cases failed\n" : "waitio: all ok\n", failed, n);
    return failed != 0;
}
