// kill-unixcall.exe <mode>: a thread loops on one kind of call and is ended with TerminateThread after 50-150 ms, then
// the process exits. Build for x86_64 (runs under fex) and aarch64; -ldxguid -lsynchronization -lntdll.
//  1 vkEnumerateInstanceExtensionProperties   2 D3D12 command allocator create/release   3 command list reset/clear/close
//  4 D3D12 fence create/release   5 D3D12 device made in the thread, then GetNodeCount
//  6 as 1 without a D3D12 device; three other threads wait (condition variable, event, WaitOnAddress, no timeout)
//  7 as 6 with 10 ms timed waits, and prints the waiters' wakeups after the kill
//  8 as 6, the thread creates and releases a 64 KiB D3D11 buffer (DXMT) instead
//  9 no unix call: the thread takes the process heap's lock (HeapLock) and waits; it is killed holding it. The scan must
//    say yes, then ExitProcess(42) must still work: the exit duty, met in every run (positive control of the scan)
// 10 as 9 without HeapLock: the scan must say no (negative control); also ExitProcess(42)
// KILL2_SCAN=1: after the kill, suspend each other thread and wait for its context (STUCK = the suspend never arrived);
//   if the kill left the process heap's lock owned, it prints "scan: not judged" with a raw write and exits with 43
// KILL2_SRV=1: the condition-variable waiter makes a server call each wakeup; KILL2_SPIN=1 adds a thread that only
// makes server calls; KILL2_SUSP=1/2: suspend (and resume) the thread before the kill.
// A hang at exit (x86_64) or STUCK threads (both) is the bug of own/wine 0015.
// KILL2_8A=1: after the kill no heap use at all (the switch is read before the kill; output goes through WriteFile only);
//   prints whether the process heap's lock was left owned by the killed thread ("orphaned heap lock yes/no"), then
//   ExitProcess(42). Modes 9 and 10 always do this.
// KILL2_MARK=1: markers M1..M5 on stderr with WriteFile (no C runtime), and a watcher thread that, 3.5 s after the kill, probes
//   what still works unless main has finished its heap call by then (syscall, msync event, server call, VirtualAlloc, a private
//   heap, the process heap) and scans the process
//   heap header for a lock owned by the killed thread. KILL2_MARKFILE=<path>: the same lines also go into a file-backed shared
//   mapping, which needs no server call, so they survive a process that is stuck. A thread killed while it owns the process
//   heap's lock leaves it owned, as on Windows; every later heap user then waits forever.
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <initguid.h>
#include <windows.h>
#include <d3d12.h>
#include <d3d11.h>
#include <stdio.h>
#include <tlhelp32.h>
#include <winternl.h>
typedef struct { NTSTATUS s; PVOID TebBaseAddress; CLIENT_ID c; ULONG_PTR a; LONG p,b; } THREAD_BASIC_INFORMATION;
typedef int (WINAPI *PEIEP)(const char*,unsigned*,void*);
static int mode; static volatile LONG n; static ID3D12Device *d; static PEIEP eiep; static ID3D12GraphicsCommandList *L; static ID3D12CommandAllocator *A; static ID3D12DescriptorHeap *H;
static volatile LONG cnt[3]; static DWORD tmo=INFINITE; static volatile LONG gt[3];
static SRWLOCK sl; static CONDITION_VARIABLE cv; static HANDLE evw; static volatile LONG adv;
static DWORD WINAPI cvwait(void *x){ SetThreadDescription(GetCurrentThread(),L"cvwait"); AcquireSRWLockExclusive(&sl); for(;;){ SleepConditionVariableSRW(&cv,&sl,tmo,0); cnt[0]++; if(getenv("KILL2_SRV")){ FILETIME a,b,c,d; GetThreadTimes(GetCurrentThread(),&a,&b,&c,&d); gt[0]++; } } return 0; }
static DWORD WINAPI evwait(void *x){ SetThreadDescription(GetCurrentThread(),L"evwait"); for(;;){ WaitForSingleObject(evw,tmo); cnt[1]++; } return 0; }
static DWORD WINAPI adwait(void *x){ SetThreadDescription(GetCurrentThread(),L"adwait"); LONG z=0; for(;;){ WaitOnAddress(&adv,&z,4,tmo); cnt[2]++; } }
static HANDLE gc_h; static volatile LONG gc_ok;
static DWORD WINAPI gc_thread(void *x){ CONTEXT c; c.ContextFlags=CONTEXT_CONTROL; GetThreadContext(gc_h,&c); gc_ok=1; return 0; }
static void scan_threads(void){ HANDLE sn=CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD,0); THREADENTRY32 te={sizeof te}; DWORD me=GetCurrentThreadId(), pid=GetCurrentProcessId();
 for(BOOL k=Thread32First(sn,&te);k;k=Thread32Next(sn,&te)){ if(te.th32OwnerProcessID!=pid||te.th32ThreadID==me) continue; HANDLE h=OpenThread(THREAD_ALL_ACCESS,0,te.th32ThreadID); if(!h) continue;
  WCHAR *nm=0; HRESULT (WINAPI *gtd)(HANDLE,PWSTR*)=(void*)GetProcAddress(GetModuleHandleA("kernel32.dll"),"GetThreadDescription"); if(gtd) gtd(h,&nm);
  { THREAD_BASIC_INFORMATION bi; unsigned char *ca=0; if(!NtQueryInformationThread(h,0,&bi,sizeof bi,0)&&bi.TebBaseAddress) ca=*(unsigned char**)((char*)bi.TebBaseAddress+0x1788);
    if(ca) printf("scan: thread %lu cpu area sim %d cb %d bell %lu\n",te.th32ThreadID,ca[0],ca[1],*(ULONG**)(ca+0x20)?**(ULONG**)(ca+0x20):999); }
  DWORD sc=SuspendThread(h); LONG s0=cnt[0]+cnt[1]+cnt[2]; Sleep(100); LONG s1=cnt[0]+cnt[1]+cnt[2]-s0; gc_h=h; gc_ok=0; HANDLE g=CreateThread(0,0,gc_thread,0,0,0); DWORD w=WaitForSingleObject(g,2000);
  printf("scan: thread %lu %ls suspend %ld, context %s, others ran %ld\n",te.th32ThreadID,nm&&*nm?nm:L"(no name)",(long)sc,w==0?"ok":"STUCK",s1); fflush(stdout); if(w==0) ResumeThread(h); }
 CloseHandle(sn); }
static DWORD WINAPI spinner(void *x){ SetThreadDescription(GetCurrentThread(),L"spinner"); for(;;){ FILETIME a,b,c,d; GetThreadTimes(GetCurrentThread(),&a,&b,&c,&d); } }
static ID3D11Device *d11; static HANDLE hl_locked, hl_never;
static DWORD WINAPI heaplocker(void *x){ if(mode==9) HeapLock(GetProcessHeap()); SetEvent(hl_locked); WaitForSingleObject(hl_never,INFINITE); return 0; }
static DWORD WINAPI th(void *x){ if(mode==5){ PFN_D3D12_CREATE_DEVICE cd=(void*)GetProcAddress(LoadLibraryA("d3d12.dll"),"D3D12CreateDevice"); cd(0,D3D_FEATURE_LEVEL_11_0,&IID_ID3D12Device,(void**)&d); }
 for(;;){ switch(mode){
  case 1: case 6: { unsigned c=0; eiep(0,&c,0); break; }
  case 2: { ID3D12CommandAllocator *a; ID3D12Device_CreateCommandAllocator(d,0,&IID_ID3D12CommandAllocator,(void**)&a); ID3D12CommandAllocator_Release(a); break; }
  case 3: { float cl[4]={0}; ID3D12CommandAllocator_Reset(A); ID3D12GraphicsCommandList_Reset(L,A,0); ID3D12GraphicsCommandList_ClearRenderTargetView(L,ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(H),cl,0,0); ID3D12GraphicsCommandList_Close(L); break; }
  case 4: { ID3D12Fence *f; ID3D12Device_CreateFence(d,0,0,&IID_ID3D12Fence,(void**)&f); ID3D12Fence_Release(f); break; }
  case 5: ID3D12Device_GetNodeCount(d); break;
  case 8: { D3D11_BUFFER_DESC bd={65536,D3D11_USAGE_DEFAULT,D3D11_BIND_VERTEX_BUFFER}; ID3D11Buffer *b=0; ID3D11Device_CreateBuffer(d11,&bd,0,&b); if(b) ID3D11Buffer_Release(b); break; } }
  InterlockedIncrement(&n); } return 0; }
static int MARK; static char *mbuf; static volatile LONG moff;
static void mnote(const char *t){ if(!mbuf) return; LONG n=lstrlenA(t), o=InterlockedExchangeAdd(&moff,n); if(o+n<65536) memcpy(mbuf+o,t,n); }
static void mark(const char *t){ if(MARK){ DWORD w; mnote(t); WriteFile(GetStdHandle(STD_ERROR_HANDLE),t,lstrlenA(t),&w,0); } }
static void mark_init(void){ char f[MAX_PATH]; if(!GetEnvironmentVariableA("KILL2_MARKFILE",f,sizeof f)) return;
  HANDLE h=CreateFileA(f,GENERIC_READ|GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,0,CREATE_ALWAYS,0,0); if(h==INVALID_HANDLE_VALUE) return;
  HANDLE m=CreateFileMappingA(h,0,PAGE_READWRITE,0,65536,0); if(m) mbuf=MapViewOfFile(m,FILE_MAP_WRITE,0,0,65536); if(mbuf) memset(mbuf,' ',65536); }
static volatile LONG heap_done; static HANDLE watch_killed, watch_done, priv_heap; static DWORD killed_tid;
static volatile LONG watch_ready;
/* a lock in the first 4 KiB of the process heap owned by tid: RTL_CRITICAL_SECTION is DebugInfo (pointer), LockCount,
   RecursionCount, OwningThread (pointer-sized); the owner sits pointer size + 8 bytes into the lock, the recursion count
   4 bytes before it, on 32 and 64 bit. Read only, no heap call. Returns how many such locks; *off = the first one's offset */
static int heap_owner_scan(DWORD tid, int *off, LONG *rec, LONG *lc){
  unsigned char *hb=(unsigned char*)GetProcessHeap(); int f=0, ps=(int)sizeof(void*);
  for(int o=ps+8;o<4096;o+=ps) if(*(ULONG_PTR*)(hb+o)==(ULONG_PTR)tid && *(LONG*)(hb+o-4)>=1 && *(LONG*)(hb+o-4)<16){
    if(!f++){ if(off) *off=o-ps-8; if(rec) *rec=*(LONG*)(hb+o-4); if(lc) *lc=*(LONG*)(hb+o-8); } }
  return f; }
static void out_raw(const char *t){ DWORD w; mnote(t); WriteFile(GetStdHandle(STD_ERROR_HANDLE),t,lstrlenA(t),&w,0); }
/* made and ready before the kill; waits for the kill, then gives main 3.5 s to finish its heap call before it probes */
static DWORD WINAPI heap_watch(void *x){ mnote("W ready\n"); watch_ready=1; char b[200]; HANDLE pe=CreateEventA(0,0,0,0);
  WaitForSingleObject(watch_killed,INFINITE);
  if(WaitForSingleObject(watch_done,3500)==0 || heap_done) return 0;
  mnote("W 3.5 s after M1 and main has not finished; probes:\n");
  wsprintfA(b,"W tick %lu ok\n",GetTickCount()); mnote(b);
  mnote("W NtYieldExecution ... "); { extern NTSTATUS NTAPI NtYieldExecution(void); NtYieldExecution(); } mnote("ok\n");
#ifdef __x86_64__
  { PRTL_CRITICAL_SECTION ll=*(PRTL_CRITICAL_SECTION*)((char*)__readgsqword(0x60)+0x110); wsprintfA(b,"W loader lock owner %lu (killed %lu) count %ld\n",(DWORD)(ULONG_PTR)ll->OwningThread,killed_tid,ll->LockCount); mnote(b); }
#endif
  mnote("W private event set+wait ... "); SetEvent(pe); WaitForSingleObject(pe,1000); mnote("ok\n");
  mnote("W CreateEvent (server) ... "); { HANDLE e2=CreateEventA(0,0,0,0); CloseHandle(e2); } mnote("ok\n");
  mnote("W VirtualAlloc 64k ... "); { void *q=VirtualAlloc(0,65536,MEM_COMMIT|MEM_RESERVE,PAGE_READWRITE); VirtualFree(q,0,MEM_RELEASE); } mnote("ok\n");
  mnote("W private heap alloc ... "); { void *q=HeapAlloc(priv_heap,0,64); HeapFree(priv_heap,0,q); } mnote("ok\n");
  { int off=0; LONG rec=0, lc=0; if(heap_owner_scan(killed_tid,&off,&rec,&lc)) wsprintfA(b,"W process heap: a lock at +0x%x is owned by the killed thread %lu (recursion %ld, lockcount %ld)\n",off,killed_tid,rec,lc);
    else wsprintfA(b,"W process heap: no lock owned by the killed thread %lu in the first 4 KiB\n",killed_tid); mnote(b); }
  mnote("W process heap alloc ... "); { void *q=HeapAlloc(GetProcessHeap(),0,64); HeapFree(GetProcessHeap(),0,q); } mnote("ok\n");
  mnote("W WriteFile ... "); mark("(watcher WriteFile)\n"); mnote("ok\n");
  return 0; }
int main(int c,char **v){ MARK=GetEnvironmentVariableA("KILL2_MARK",0,0)>0; if(MARK) mark_init(); mode=c>1?atoi(v[1]):0; srand(GetTickCount()^GetCurrentProcessId());
 int A8=GetEnvironmentVariableA("KILL2_8A",0,0)>0; /* read now: the A variant allocates from the process heap */
 int SCAN=GetEnvironmentVariableA("KILL2_SCAN",0,0)>0; /* the same: getenv after the kill can wait on the heap lock */
 if(mode==9||mode==10){ char b[120]; int off=0; hl_locked=CreateEventA(0,1,0,0); hl_never=CreateEventA(0,1,0,0);
   HANDLE T=CreateThread(0,0,heaplocker,0,0,0); DWORD tid=GetThreadId(T); WaitForSingleObject(hl_locked,INFINITE);
   TerminateThread(T,1); WaitForSingleObject(T,5000);
   int f=heap_owner_scan(tid,&off,0,0); /* no heap call from here on */
   if(f) wsprintfA(b,"mode %d: orphaned heap lock yes (+0x%x); exit with 42\n",mode,off); else wsprintfA(b,"mode %d: orphaned heap lock no; exit with 42\n",mode);
   out_raw(b); ExitProcess(42); }
 eiep=(PEIEP)GetProcAddress(LoadLibraryA("vulkan-1.dll"),"vkEnumerateInstanceExtensionProperties");
 if(mode==8){ HRESULT (WINAPI *c11)(void*,int,HMODULE,UINT,const void*,UINT,UINT,ID3D11Device**,void*,void*)=(void*)GetProcAddress(LoadLibraryA("d3d11.dll"),"D3D11CreateDevice");
   if(!c11||c11(0,1,0,0,0,0,7,&d11,0,0)){ puts("no d3d11 device"); return 1; } evw=CreateEventA(0,1,0,0); CreateThread(0,0,cvwait,0,0,0); CreateThread(0,0,evwait,0,0,0); CreateThread(0,0,adwait,0,0,0); Sleep(20); }
 if(mode==7){ mode=6; tmo=10; }
 if(mode==6){ evw=CreateEventA(0,1,0,0); CreateThread(0,0,cvwait,0,0,0); CreateThread(0,0,evwait,0,0,0); CreateThread(0,0,adwait,0,0,0); if(getenv("KILL2_SPIN")) CreateThread(0,0,spinner,0,0,0); Sleep(20); }
 if(mode!=5&&mode!=6&&mode!=8){ PFN_D3D12_CREATE_DEVICE cd=(void*)GetProcAddress(LoadLibraryA("d3d12.dll"),"D3D12CreateDevice"); if(cd(0,D3D_FEATURE_LEVEL_11_0,&IID_ID3D12Device,(void**)&d)) { puts("no device"); return 1; }
  ID3D12Device_CreateCommandAllocator(d,0,&IID_ID3D12CommandAllocator,(void**)&A); ID3D12Device_CreateCommandList(d,0,0,A,0,&IID_ID3D12GraphicsCommandList,(void**)&L); ID3D12GraphicsCommandList_Close(L);
  D3D12_DESCRIPTOR_HEAP_DESC dh={D3D12_DESCRIPTOR_HEAP_TYPE_RTV,1}; ID3D12Device_CreateDescriptorHeap(d,&dh,&IID_ID3D12DescriptorHeap,(void**)&H);
  D3D12_HEAP_PROPERTIES hp={D3D12_HEAP_TYPE_DEFAULT}; D3D12_RESOURCE_DESC td={D3D12_RESOURCE_DIMENSION_TEXTURE2D,0,64,64,1,1,DXGI_FORMAT_R8G8B8A8_UNORM,{1,0},0,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET}; ID3D12Resource *t;
  ID3D12Device_CreateCommittedResource(d,&hp,0,&td,D3D12_RESOURCE_STATE_RENDER_TARGET,0,&IID_ID3D12Resource,(void**)&t); ID3D12Device_CreateRenderTargetView(d,t,0,ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(H)); }
 HANDLE T=CreateThread(0,0,th,0,0,0); killed_tid=GetThreadId(T); Sleep(mode==5?1500:50+rand()%100); if(getenv("KILL2_SUSP")){ CONTEXT cx; cx.ContextFlags=CONTEXT_CONTROL; SuspendThread(T); GetThreadContext(T,&cx); if(atoi(getenv("KILL2_SUSP"))==2){ ResumeThread(T); Sleep(50); } }
 if(MARK){ priv_heap=HeapCreate(0,0,0); watch_killed=CreateEventA(0,1,0,0); watch_done=CreateEventA(0,1,0,0); CreateThread(0,0,heap_watch,0,0,0); while(!watch_ready) Sleep(1); }
 mark("M1 before terminate\n"); TerminateThread(T,1); if(MARK) SetEvent(watch_killed); mark("M2 after terminate\n"); DWORD w=WaitForSingleObject(T,5000); mark(w?"M3 wait TIMEOUT\n":"M3 wait ok\n");
 if(A8){ /* the case this exists for: is the process heap's lock left owned by the killed thread? (read only, no heap call) */
   out_raw(heap_owner_scan(killed_tid,0,0,0)?"8a: orphaned heap lock yes; exit with 42\n":"8a: orphaned heap lock no; exit with 42\n"); ExitProcess(42); }
 /* the scan's printf and thread snapshot use the process heap; with its lock left by the killed thread (Windows does the
    same) they would wait forever, so such a run says so with a raw write, before any heap use, and is not judged */
 if(SCAN && heap_owner_scan(killed_tid,0,0,0)){ out_raw("scan: not judged: the killed thread left the process heap's lock; exit with 43\n"); ExitProcess(43); }
 if(MARK){ mark("M4a heap start\n"); void *hp=HeapAlloc(GetProcessHeap(),0,100); HeapFree(GetProcessHeap(),0,hp); heap_done=1; SetEvent(watch_done); mark("M4 heap ok\n");
   { char b2[120]; wsprintfA(b2,"M5 healthy: heap fields owned by the killed tid: %d\n",heap_owner_scan(killed_tid,0,0,0)); mark(b2); } }
 printf("kill2 mode %d: %ld calls, wait %s, exiting\n",mode,n,w?"TIMEOUT":"ok"); fflush(stdout); if(tmo!=INFINITE){ LONG a=cnt[0],b=cnt[1],c2=cnt[2]; Sleep(200); LONG g=gt[0]; Sleep(1); printf("waiters after kill: %ld %ld %ld wakeups in 200 ms, server calls %ld\n",cnt[0]-a,cnt[1]-b,cnt[2]-c2,gt[0]); fflush(stdout); }
 if(SCAN) scan_threads(); ExitProcess(0); }
