/* arm64-writecopy.c: writes to a view that was mapped without write access and then made copy-on-write must stay
 * private: the file and the other views of the section keep their bytes. On macOS Wine maps such a view MAP_SHARED,
 * so before athei/wine df1277f6 only the page protection changed and the write reached the file.
 * The cases are those of the test that commit adds to Wine's dlls/kernel32/tests/virtual.c (test_view_writecopy and
 * test_view_writecopy_race, lgpl-2.1-or-later), rewritten as a standalone program: each check prints PASS or FAIL
 * with its case number and name, then "writecopy: k of n checks passed" and "done" when all passed; exit 0 only then.
 *   case 0-5  write one page of a 4-page view (VirtualProtect to PAGE_[EXECUTE_]WRITECOPY, WriteProcessMemory, or a
 *             FILE_MAP_COPY view), then compare the view, a second view and the file
 *   ro 0-3    ours: the file opened without write access, a read-only section, written through WriteProcessMemory,
 *             VirtualProtect(PAGE_WRITECOPY) or a FILE_MAP_COPY view; prints an INFO line with what the write did
 *   race 0-1  a thread keeps writing a copy-on-write page while the main thread sets the whole view copy-on-write
 *             again for 200 ms: no write may be lost and no VirtualProtect call may fail
 * Being a rewrite of that test, this file is lgpl-2.1-or-later too. Build: x86_64-, i686- or aarch64-w64-mingw32-clang -O2. */
#include <stdio.h>
#include <string.h>
#include <windows.h>

static int checks, passed;
static void check(const char *ctx, const char *name, int ok, const char *got)
{
    checks++; if (ok) passed++;
    printf("%s %s %s%s%s\n", ok ? "PASS" : "FAIL", ctx, name, ok || !got ? "" : " got ", ok || !got ? "" : got);
}
static char got4[8];
static const char *g4(const char *p) { memcpy(got4, p, 4); got4[4] = 0; return got4; }

static void view_writecopy(DWORD page)
{
    static const struct { DWORD file_access, map_prot, view_access, prot; } tests[] = {
        { GENERIC_READ | GENERIC_WRITE, PAGE_READWRITE, FILE_MAP_READ, PAGE_WRITECOPY },
        { GENERIC_READ | GENERIC_WRITE | GENERIC_EXECUTE, PAGE_EXECUTE_READWRITE, FILE_MAP_READ | FILE_MAP_EXECUTE, PAGE_WRITECOPY },
        { GENERIC_READ | GENERIC_WRITE | GENERIC_EXECUTE, PAGE_EXECUTE_READWRITE, FILE_MAP_READ | FILE_MAP_EXECUTE, PAGE_EXECUTE_WRITECOPY },
        { GENERIC_READ | GENERIC_WRITE | GENERIC_EXECUTE, PAGE_EXECUTE_READWRITE, FILE_MAP_READ | FILE_MAP_EXECUTE, 0 }, /* WriteProcessMemory */
        { GENERIC_READ | GENERIC_WRITE, PAGE_READWRITE, FILE_MAP_COPY, 0 },
        { GENERIC_READ, PAGE_READONLY, FILE_MAP_READ, PAGE_WRITECOPY },
    };
    char path[MAX_PATH], name[MAX_PATH], buf[4], ctx[16];
    DWORD old, prot, size, i, j; SIZE_T written; char *view, *other; HANDLE file, map; BOOL ret;

    GetTempPathA(MAX_PATH, path); GetTempFileNameA(path, "map", 0, name);
    for (i = 0; i < sizeof(tests) / sizeof(tests[0]); i++) {
        BOOL writable = (tests[i].file_access & GENERIC_WRITE) != 0;
        sprintf(ctx, "case %lu", i);
        file = CreateFileA(name, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, 0);
        for (j = 0; j < 4; j++) { SetFilePointer(file, j * page, NULL, FILE_BEGIN); WriteFile(file, "file", 4, &size, NULL); }
        SetFilePointer(file, 4 * page, NULL, FILE_BEGIN); SetEndOfFile(file); CloseHandle(file);

        file = CreateFileA(name, tests[i].file_access, 0, NULL, OPEN_EXISTING, 0, 0);
        map = CreateFileMappingA(file, NULL, tests[i].map_prot, 0, 0, NULL);
        view = map ? MapViewOfFile(map, tests[i].view_access, 0, 0, 0) : NULL;
        other = map ? MapViewOfFile(map, writable ? FILE_MAP_WRITE : FILE_MAP_READ, 0, 0, 0) : NULL;
        check(ctx, "setup", file != INVALID_HANDLE_VALUE && map && view && other, NULL);
        if (!view || !other) { if (file != INVALID_HANDLE_VALUE) CloseHandle(file); continue; }

        prot = 0; ret = TRUE;
        if (tests[i].prot) ret = VirtualProtect(view + page, page, tests[i].prot, &prot);
        check(ctx, "protect", ret, NULL);
        if (ret) {
            if ((tests[i].view_access & FILE_MAP_EXECUTE) && !tests[i].prot)
                check(ctx, "writeprocessmemory", WriteProcessMemory(GetCurrentProcess(), view + page, "view", 4, &written), NULL);
            else memcpy(view + page, "view", 4);
            check(ctx, "view-has-write", !memcmp(view + page, "view", 4), g4(view + page));
            check(ctx, "other-view-unchanged", !memcmp(other + page, "file", 4), g4(other + page));
            if (tests[i].prot) {
                VirtualProtect(view + page, page, prot, &old);
                check(ctx, "kept-under-old-protection", !memcmp(view + page, "view", 4), g4(view + page));
                VirtualProtect(view + page, page, tests[i].prot, &old);
                check(ctx, "kept-when-copy-on-write-again", !memcmp(view + page, "view", 4), g4(view + page));
                memcpy(view + page, "copy", 4);
                check(ctx, "other-view-unchanged-2", !memcmp(other + page, "file", 4), g4(other + page));
            }
        }
        if (writable && tests[i].view_access != FILE_MAP_COPY) {
            memcpy(other, "next", 4); memcpy(other + 2 * page, "next", 4);
            check(ctx, "first-page-follows-file", !memcmp(view, "next", 4), g4(view));
            check(ctx, "third-page-follows-file", !memcmp(view + 2 * page, "next", 4), g4(view + 2 * page));
        }
        UnmapViewOfFile(other); UnmapViewOfFile(view); CloseHandle(map);
        SetFilePointer(file, page, NULL, FILE_BEGIN); ReadFile(file, buf, 4, &size, NULL);
        check(ctx, "file-unchanged", !memcmp(buf, "file", 4), g4(buf));
        CloseHandle(file);
    }
    DeleteFileA(name);
}

/* ours, not in Wine's test: the file is opened WITHOUT write access and the section is read-only. WriteProcessMemory
 * (which makes the page copy-on-write itself) and VirtualProtect(PAGE_WRITECOPY) + a plain store, each on its own
 * fresh file. Whatever the calls return, the file and a second view must keep their bytes. Prints what the write did. */
static void readonly_file(DWORD page)
{
    static const struct { DWORD file_access, map_prot, view_access; int wpm; } tests[] = {
        { GENERIC_READ, PAGE_READONLY, FILE_MAP_READ, 1 },
        { GENERIC_READ | GENERIC_EXECUTE, PAGE_EXECUTE_READ, FILE_MAP_READ | FILE_MAP_EXECUTE, 1 },
        { GENERIC_READ | GENERIC_EXECUTE, PAGE_EXECUTE_READ, FILE_MAP_READ | FILE_MAP_EXECUTE, 0 },
        { GENERIC_READ, PAGE_WRITECOPY, FILE_MAP_COPY, 0 },
    };
    char path[MAX_PATH], name[MAX_PATH], buf[4], ctx[16], msg[64];
    DWORD old, size, i, j; SIZE_T written; char *view, *other; HANDLE file, map; BOOL ret;

    GetTempPathA(MAX_PATH, path); GetTempFileNameA(path, "mro", 0, name);
    for (i = 0; i < sizeof(tests) / sizeof(tests[0]); i++) {
        sprintf(ctx, "ro %lu", i);
        file = CreateFileA(name, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, 0);
        for (j = 0; j < 4; j++) { SetFilePointer(file, j * page, NULL, FILE_BEGIN); WriteFile(file, "file", 4, &size, NULL); }
        SetFilePointer(file, 4 * page, NULL, FILE_BEGIN); SetEndOfFile(file); CloseHandle(file);

        file = CreateFileA(name, tests[i].file_access, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, 0);
        map = CreateFileMappingA(file, NULL, tests[i].map_prot, 0, 0, NULL);
        view = map ? MapViewOfFile(map, tests[i].view_access, 0, 0, 0) : NULL;
        other = map ? MapViewOfFile(map, FILE_MAP_READ, 0, 0, 0) : NULL;
        check(ctx, "setup", file != INVALID_HANDLE_VALUE && map && view && other, NULL);
        if (!view || !other) { if (file != INVALID_HANDLE_VALUE) CloseHandle(file); continue; }
        if (tests[i].wpm) {
            ret = WriteProcessMemory(GetCurrentProcess(), view + page, "view", 4, &written);
            sprintf(msg, "WriteProcessMemory %s (error %lu)", ret ? "ok" : "failed", ret ? 0 : GetLastError());
        } else if (tests[i].view_access == FILE_MAP_COPY) {
            memcpy(view + page, "view", 4); ret = TRUE; sprintf(msg, "store into a FILE_MAP_COPY view");
        } else {
            ret = VirtualProtect(view + page, page, PAGE_WRITECOPY, &old);
            if (ret) memcpy(view + page, "view", 4);
            sprintf(msg, "VirtualProtect(PAGE_WRITECOPY) %s (error %lu)", ret ? "ok" : "failed", ret ? 0 : GetLastError());
        }
        printf("INFO %s %s, view now has %s\n", ctx, msg, g4(view + page));
        check(ctx, "other-view-unchanged", !memcmp(other + page, "file", 4), g4(other + page));
        UnmapViewOfFile(other); UnmapViewOfFile(view); CloseHandle(map); CloseHandle(file);
        file = CreateFileA(name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, 0);
        SetFilePointer(file, page, NULL, FILE_BEGIN); ReadFile(file, buf, 4, &size, NULL); CloseHandle(file);
        check(ctx, "file-unchanged", !memcmp(buf, "file", 4), g4(buf));
    }
    DeleteFileA(name);
}

struct writer { volatile LONG *ptr; volatile LONG stop; LONG writes, lost; };
static DWORD WINAPI writer_thread(void *arg)
{
    struct writer *w = arg; unsigned int i;
    while (!w->stop) {
        *w->ptr = ++w->writes;
        for (i = 0; i < 20; i++) { if (*w->ptr == w->writes) continue; w->lost++; break; }
    }
    return 0;
}

static void view_writecopy_race(DWORD page)
{
    static const struct { DWORD access, prot; } tests[] = {
        { FILE_MAP_READ, PAGE_WRITECOPY }, { FILE_MAP_READ | FILE_MAP_EXECUTE, PAGE_EXECUTE_WRITECOPY } };
    struct writer w; DWORD old, start, calls, failed, i; HANDLE map, th; char *view, ctx[16], msg[96];

    for (i = 0; i < 2; i++) {
        sprintf(ctx, "race %lu", i);
        map = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_EXECUTE_READWRITE, 0, 4 * page, NULL);
        view = map ? MapViewOfFile(map, tests[i].access, 0, 0, 0) : NULL;
        if (!view || !VirtualProtect(view + page, page, tests[i].prot, &old)) { check(ctx, "setup", 0, NULL); continue; }
        memset(&w, 0, sizeof(w)); w.ptr = (LONG *)(view + page);
        th = CreateThread(NULL, 0, writer_thread, &w, 0, NULL);
        calls = failed = 0;
        for (start = GetTickCount(); GetTickCount() - start < 200; calls++)
            if (!VirtualProtect(view, 4 * page, tests[i].prot, &old)) failed++;
        w.stop = 1; WaitForSingleObject(th, INFINITE); CloseHandle(th);
        sprintf(msg, "%lu of %lu", failed, calls); check(ctx, "no-protect-failed", !failed, msg);
        check(ctx, "something-written", w.writes > 0, NULL);
        sprintf(msg, "%ld of %ld writes in %lu calls", w.lost, w.writes, calls); check(ctx, "no-write-lost", !w.lost, msg);
        UnmapViewOfFile(view); CloseHandle(map);
    }
}

int main(void)
{
    SYSTEM_INFO si; GetSystemInfo(&si);
    setvbuf(stdout, NULL, _IONBF, 0);
    view_writecopy(si.dwPageSize);
    readonly_file(si.dwPageSize);
    view_writecopy_race(si.dwPageSize);
    printf("writecopy: %d of %d checks passed\n", passed, checks);
    if (passed != checks) return 1;
    printf("done\n");
    return 0;
}
