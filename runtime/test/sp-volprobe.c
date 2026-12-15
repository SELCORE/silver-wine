/* Silver Wine test: prints how Wine answers the volume and free-space calls an installer makes
 * (Qt QStorageInfo uses GetVolumePathNameW, then GetVolumeInformationW and GetDiskFreeSpaceExW on the
 * volume root). Built for the external-disk report: "Storage available: -1B" for Z:\Volumes\... paths.
 * It opens no window and changes nothing.
 *   x86_64-w64-mingw32-gcc -municode -O1 -o sp-volprobe.exe sp-volprobe.c -lole32 -lshell32 -luuid
 *   wine sp-volprobe.exe [more paths to probe] */
#ifndef UNICODE
#define UNICODE
#endif
#define _UNICODE
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
static void out(const char *tag, const wchar_t *w) {
  char b[2048]; WideCharToMultiByte(CP_UTF8, 0, w ? w : L"(null)", -1, b, sizeof b, 0, 0); printf("%s%s\n", tag, b);
}
static void probe(const wchar_t *p) {
  wchar_t vol[MAX_PATH] = L"", name[MAX_PATH] = L"", fs[64] = L"", fin[1024] = L"";
  ULARGE_INTEGER a, t, f; DWORD serial = 0, ml = 0, fl = 0;
  out("\n== path: ", p);
  if (GetVolumePathNameW(p, vol, MAX_PATH)) out("  GetVolumePathName: ", vol); else printf("  GetVolumePathName FAILED err=%lu\n", GetLastError());
  if (vol[0]) {
    if (GetVolumeInformationW(vol, name, MAX_PATH, &serial, &ml, &fl, fs, 64)) { out("  GetVolumeInformation(vol) ok fs=", fs); out("    label=", name); }
    else printf("  GetVolumeInformation(vol) FAILED err=%lu  <- Qt QStorageInfo would be invalid (-1 bytes)\n", GetLastError());
    if (GetDiskFreeSpaceExW(vol, &a, &t, &f)) printf("  GetDiskFreeSpaceEx(vol): avail=%llu total=%llu\n", a.QuadPart, t.QuadPart);
    else printf("  GetDiskFreeSpaceEx(vol) FAILED err=%lu\n", GetLastError());
  }
  if (GetDiskFreeSpaceExW(p, &a, &t, &f)) printf("  GetDiskFreeSpaceEx(path): avail=%llu total=%llu\n", a.QuadPart, t.QuadPart);
  else printf("  GetDiskFreeSpaceEx(path) FAILED err=%lu\n", GetLastError());
  printf("  GetDriveType(vol)=%u\n", vol[0] ? GetDriveTypeW(vol) : 0);
  HANDLE h = CreateFileW(p, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, 0, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
  if (h != INVALID_HANDLE_VALUE) {
    if (GetFinalPathNameByHandleW(h, fin, 1024, 0)) out("  GetFinalPathNameByHandle: ", fin); else printf("  GetFinalPathNameByHandle FAILED err=%lu\n", GetLastError());
    CloseHandle(h);
  } else printf("  (cannot open: err=%lu)\n", GetLastError());
}
int wmain(int argc, wchar_t **argv) {
  wchar_t b[1024]; PWSTR k = 0;
  GetCurrentDirectoryW(1024, b); out("cwd: ", b);
  GetModuleFileNameW(0, b, 1024); out("exe: ", b);
  if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_ProgramFiles, 0, 0, &k))) { out("ProgramFiles: ", k); CoTaskMemFree(k); }
  if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, 0, &k))) { out("LocalAppData: ", k); CoTaskMemFree(k); }
  DWORD d = GetLogicalDrives(); printf("drives:"); for (int i = 0; i < 26; i++) if (d & (1u << i)) printf(" %c:", 'A' + i); printf("\n");
  probe(L"C:\\Program Files");
  probe(L"C:\\");
  probe(L"Z:\\");
  for (int i = 1; i < argc; i++) probe(argv[i]);
  return 0;
}
