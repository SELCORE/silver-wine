// try-fault-suspend.exe <seconds> <mode>: win32u's unix-side __TRY. mode 1 (default): thread B calls SetDIBits with a
// 24-bit source at an unreadable address for a 32-bit bitmap, so win32u converts the pixels inside its __TRY
// (convert_bitmapinfo), faults on the first read and its handler jumps back (with longjmp before the fix). Thread S
// makes server calls nonstop, thread M suspends S, reads its context and resumes it. A longjmp that restores the
// mask for every thread lets the suspend signal in while S is inside a server call. Prints ok or FAIL/HANG.
// The source format must differ from the bitmap's: a source in the bitmap's own format is copied outside the __TRY.
// The faulting call must leave nothing behind: the earlier form of this test (AddFontMemResourceEx with a bad count
// pointer) kept one copy of the font per call, 15 to 23 GB in 20 s, and drove the Mac into critical memory pressure.
// So the program also watches its own working set and fails when the peak grew by more than 512 MB.
// mode 0: no faulting thread. mode 2: the control of the memory check, no faults: it touches 768 MB and must say FAIL.
#define PSAPI_VERSION 2
#include <windows.h>
#include <winternl.h>
#include <psapi.h>
#include <stdio.h>
#define GROW_MAX_MB 512
static volatile LONG quit, ns, nm, nb, nbok; static HANDLE hs;
static volatile LONG nbad, bfail; static char badmsg[200];
typedef struct { NTSTATUS s; PVOID teb; CLIENT_ID cid; ULONG_PTR aff; LONG pri, bpri; } TBI;
static const BITMAPINFO bi24={{sizeof(BITMAPINFOHEADER),16,16,1,24,BI_RGB,0,0,0,0,0},{{0,0,0,0}}};
// the one call of this test: 16 lines of 24-bit pixels at src into a 32-bit bitmap; returns the lines it stored
static int put(HDC dc,HBITMAP bm,const void *src){ return SetDIBits(dc,bm,0,16,src,&bi24,DIB_RGB_COLORS); }
static DWORD WINAPI srv(void *x){ (void)x; DWORD me=GetCurrentThreadId(); while(!quit){ TBI b; ULONG len=0; NTSTATUS st=NtQueryInformationThread(GetCurrentThread(),0,&b,sizeof b,&len);
  if(st||len!=sizeof b||(DWORD)(ULONG_PTR)b.cid.UniqueThread!=me||(DWORD)(ULONG_PTR)b.cid.UniqueProcess!=GetCurrentProcessId()){ if(!nbad++) sprintf(badmsg,"status %lx len %lu tid %lu",(unsigned long)st,len,(unsigned long)(ULONG_PTR)b.cid.UniqueThread); }
  InterlockedIncrement(&ns); } return 0; }
static DWORD WINAPI sus(void *x){ (void)x; while(!quit){ CONTEXT c; c.ContextFlags=CONTEXT_CONTROL; SuspendThread(hs); GetThreadContext(hs,&c); ResumeThread(hs); InterlockedIncrement(&nm); } return 0; }
static DWORD WINAPI bad(void *x){ (void)x; static BYTE src[16*16*3]; HDC dc=CreateCompatibleDC(0); HBITMAP bm=CreateBitmap(16,16,1,32,0);
  // this thread's own bitmap must take a 24-bit source too, or the calls below return 0 without any fault
  if(!dc||!bm||put(dc,bm,src)!=16){ bfail=1; return 0; }
  while(!quit){ if(put(dc,bm,(void*)16)) InterlockedIncrement(&nbok); InterlockedIncrement(&nb); } return 0; }
// the peak of the working set so far in MB (the working set itself where that reads higher); 0 when Wine gives no numbers
static SIZE_T mem(void){ PROCESS_MEMORY_COUNTERS m; memset(&m,0,sizeof m); m.cb=sizeof m; GetProcessMemoryInfo(GetCurrentProcess(),&m,sizeof m);
  return (m.PeakWorkingSetSize>m.WorkingSetSize?m.PeakWorkingSetSize:m.WorkingSetSize)>>20; }
int main(int c,char**v){ setvbuf(stdout,0,_IONBF,0); double sec=c>1?atof(v[1]):10; int mode=c>2?atoi(v[2]):1;
  // the same call with a readable source must convert and store the pixels, or the faulting call tests nothing
  { HDC dc=CreateCompatibleDC(0); HBITMAP bm=CreateBitmap(16,16,1,32,0); static BYTE src[16*16*3]; DWORD px[16*16]; memset(src,0x5a,sizeof src); memset(px,0,sizeof px);
    int n=put(dc,bm,src); GetBitmapBits(bm,sizeof px,px);
    printf("conversion check: %d lines, first pixel %06lx\n",n,(unsigned long)(px[0]&0xffffff)); if(n!=16||(px[0]&0xffffff)!=0x5a5a5a){ puts("FAIL setup: a 24-bit source was not converted into the 32-bit bitmap"); return 2; }
    DeleteObject(bm); DeleteDC(dc); }
  SIZE_T m0=mem(),p1;   // the base is the peak so far: what the start-up of the process took does not count
  hs=CreateThread(0,0,srv,0,0,0); CreateThread(0,0,sus,0,0,0); if(mode==1) CreateThread(0,0,bad,0,0,0);
  if(mode==2){ SIZE_T sz=(SIZE_T)768<<20; volatile char *p=VirtualAlloc(0,sz,MEM_COMMIT|MEM_RESERVE,PAGE_READWRITE); if(!p){ puts("control: no 768 MB"); return 2; } for(SIZE_T i=0;i<sz;i+=4096) p[i]=1; }
  DWORD t0=GetTickCount(); LONG ps=0,pm=0; DWORD last=GetTickCount();
  while(GetTickCount()-t0<sec*1000){ Sleep(200); if(ns!=ps||nm!=pm){ ps=ns; pm=nm; last=GetTickCount(); } else if(GetTickCount()-last>5000){ printf("HANG: server calls %ld, suspends %ld, faults %ld (stalled 5 s)\n",ns,nm,nb); TerminateProcess(GetCurrentProcess(),3); }
    p1=mem(); if(m0&&p1>m0+2*GROW_MAX_MB){ printf("FAIL memory: working set %lu MB at the start, peak %lu MB after %ld faulting calls; stopped early\n",(unsigned long)m0,(unsigned long)p1,nb); TerminateProcess(GetCurrentProcess(),5); } }
  quit=1; Sleep(300); if(nbad){ printf("FAIL: %ld wrong server replies, first: %s\n",nbad,badmsg); TerminateProcess(GetCurrentProcess(),4); }
  if(nbok){ printf("FAIL: %ld of %ld calls with an unreadable source returned success\n",nbok,nb); TerminateProcess(GetCurrentProcess(),6); }
  if(mode==1&&!nb){   // bfail leaves nb at 0 too
    printf("FAIL: the faulting thread made %ld calls%s\n",nb,bfail?": its own bitmap did not take a 24-bit source":""); TerminateProcess(GetCurrentProcess(),7); }
  p1=mem();
  if(!m0) puts("memory: not measured, the working set reads 0");
  else if(p1>m0+GROW_MAX_MB){ printf("FAIL memory: working set %lu MB at the start, peak %lu MB (limit: %d MB more)\n",(unsigned long)m0,(unsigned long)p1,GROW_MAX_MB); TerminateProcess(GetCurrentProcess(),5); }
  else printf("memory: working set %lu MB at the start, peak %lu MB\n",(unsigned long)m0,(unsigned long)p1);
  if(mode==2){ puts("control: the memory check did not fire"); TerminateProcess(GetCurrentProcess(),0); }
  printf("ok: server calls %ld, suspends %ld, faulting calls %ld\n",ns,nm,nb); TerminateProcess(GetCurrentProcess(),0); return 0; }
