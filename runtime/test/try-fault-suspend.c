// try-fault-suspend.exe <seconds> <faults 0|1> (needs tryfont.ttf, any truetype font, in the current folder): win32u's unix-side __TRY. Thread B calls AddFontMemResourceEx with a bad count
// pointer, so win32u faults on the write and its __TRY handler jumps back (with longjmp before the fix). Thread S
// makes server calls nonstop, thread M suspends S, reads its context and resumes it. A longjmp that restores the
// mask for every thread lets the suspend signal in while S is inside a server call. Prints ok or FAIL/HANG.
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
static volatile LONG quit, ns, nm, nb, nbok; static HANDLE hs; static void *font; static DWORD fsize;
static volatile LONG nbad; static char badmsg[200];
typedef struct { NTSTATUS s; PVOID teb; CLIENT_ID cid; ULONG_PTR aff; LONG pri, bpri; } TBI;
static DWORD WINAPI srv(void *x){ DWORD me=GetCurrentThreadId(); while(!quit){ TBI b; ULONG len=0; NTSTATUS st=NtQueryInformationThread(GetCurrentThread(),0,&b,sizeof b,&len);
  if(st||len!=sizeof b||(DWORD)(ULONG_PTR)b.cid.UniqueThread!=me||(DWORD)(ULONG_PTR)b.cid.UniqueProcess!=GetCurrentProcessId()){ if(!nbad++) sprintf(badmsg,"status %lx len %lu tid %lu",(unsigned long)st,len,(unsigned long)(ULONG_PTR)b.cid.UniqueThread); }
  InterlockedIncrement(&ns); } return 0; }
static DWORD WINAPI sus(void *x){ while(!quit){ CONTEXT c; c.ContextFlags=CONTEXT_CONTROL; SuspendThread(hs); GetThreadContext(hs,&c); ResumeThread(hs); InterlockedIncrement(&nm); } return 0; }
static DWORD WINAPI bad(void *x){ while(!quit){ HANDLE h=AddFontMemResourceEx(font,fsize,0,(DWORD*)16); if(h){ nbok++; RemoveFontMemResourceEx(h); } InterlockedIncrement(&nb); } return 0; }
int main(int c,char**v){ setvbuf(stdout,0,_IONBF,0); double sec=c>1?atof(v[1]):10; int faults=c>2?atoi(v[2]):1;
  HANDLE f=CreateFileA("tryfont.ttf",GENERIC_READ,1,0,OPEN_EXISTING,0,0); if(f==INVALID_HANDLE_VALUE){ puts("FAIL no tryfont.ttf"); return 2; }
  fsize=GetFileSize(f,0); font=malloc(fsize); DWORD rd; ReadFile(f,font,fsize,&rd,0); CloseHandle(f);
  { DWORD n=0; HANDLE h=AddFontMemResourceEx(font,fsize,0,&n); printf("font check: handle %p, %lu fonts\n",h,n); if(!h){ puts("FAIL font not accepted"); return 2; } RemoveFontMemResourceEx(h); }
  hs=CreateThread(0,0,srv,0,0,0); CreateThread(0,0,sus,0,0,0); if(faults) CreateThread(0,0,bad,0,0,0);
  DWORD t0=GetTickCount(); LONG ps=0,pm=0; DWORD last=GetTickCount();
  while(GetTickCount()-t0<sec*1000){ Sleep(200); if(ns!=ps||nm!=pm){ ps=ns; pm=nm; last=GetTickCount(); } else if(GetTickCount()-last>5000){ printf("HANG: server calls %ld, suspends %ld, faults %ld (stalled 5 s)\n",ns,nm,nb); TerminateProcess(GetCurrentProcess(),3); } }
  quit=1; Sleep(300); if(nbad){ printf("FAIL: %ld wrong server replies, first: %s\n",nbad,badmsg); TerminateProcess(GetCurrentProcess(),4); }
  printf("ok: server calls %ld, suspends %ld, faulting calls %ld (%ld returned a handle)\n",ns,nm,nb,nbok); TerminateProcess(GetCurrentProcess(),0); return 0; }
