/* gdi-kill-probe (g9) [kills] [ceiling seconds] [kstyle]: threads doing GDI work on memory DCs (no window: bitmaps, fonts, text,
   blits, regions) are killed 1-3 ms after they began that work, half suspended first. A probe thread doing the same work must
   keep going: if a killed thread took a lock with it, the probe stops. The verdict does not depend on speed: it passes only
   after the given number of kills (default 18000); if the ceiling comes first it says so and does not pass.
   Not its subject: a thread killed while it starts (the loader's lock) or inside the process heap leaves that lock owned on
   Windows too. So a thread is killed only once it has begun its GDI work, and after every round, while the handles of the
   killed threads are still open (no new thread can have their ids), the test reads the process heap's lock: if one of
   them owns it, the run says "not judged" and exits with 43. Any other hang is a FAIL: threads made before the first
   kill (a new one needs the loader and the heap to start) then say which steps still work, each on objects of its own,
   and the list ends with the heap lock's owner and count (a thread killed in the few instructions between the lock's
   count and its owner would show there as "no owner" with a count that is not -1; that case is not told apart).
   The run also counts in which step each thread was when it was killed, and fails if the kills did not spread over
   the work.
   A killed thread leaves the objects it had made (about 4 per kill), and the handle table holds 65536: left alone, it
   is full after some 17000 kills, and from then on every call fails at once and the kills test nothing. So each
   thread notes what it has made, a thread made before the first kill deletes what the
   killed ones left after every round (if that stops, it is a hang like the probe's), and the probe fails the run if
   one of its own calls fails.
   Controls: kstyle 2 kills a thread that holds the heap's lock (the run must say not judged), kstyle 3 leaves that
   thread alive (the run must fail), kstyle 4 does not delete what the killed threads left (the probe must see the
   table fill up: "control ok"). */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
static unsigned rnd(void){ static LONG s=4242; return (unsigned)InterlockedExchangeAdd(&s,0x9E3779B9)*2654435761u>>8; }
static const char *stepname[]={"CreateCompatibleDC","CreateBitmap","SelectObject(bitmap)","CreateFont","SelectObject(font)","TextOut","GetTextExtentPoint32","CreateRectRgn/EllipticRgn","CombineRgn","FillRgn","CreateCompatibleDC(dc)","CreateCompatibleBitmap","SelectObject(bm2)","BitBlt","StretchBlt","GetDIBits","DeleteDC(dc2)","DeleteObject(bm2)","DeleteObject(rgns)","SelectObject(old font)","DeleteObject(font)","SelectObject(old bm)","DeleteObject(bm)","DeleteDC","done"};
/* st: the step it is in, -1 until it has begun; bad: its first step that failed, plus 1;
   o: what it has made and not yet deleted (dc, bm, f, r1, r2, dc2, bm2) */
struct hs { volatile LONG st, bad; volatile HGDIOBJ o[7]; };
#define S(n) (s->st=(n))
#define OK(x) do{ if(!(x)&&!s->bad) s->bad=s->st+1; }while(0)
static HGDIOBJ mk(struct hs *s,int i,HGDIOBJ h){ s->o[i]=h; OK(h); return h; }
static void work(struct hs *s){
  S(0); HDC dc=mk(s,0,CreateCompatibleDC(0)); S(1); HBITMAP bm=mk(s,1,CreateBitmap(64+rnd()%64,64,1,32,0)); S(2); HGDIOBJ ob=SelectObject(dc,bm);
  S(3); HFONT f=mk(s,2,CreateFontA(10+rnd()%20,0,0,0,FW_NORMAL,0,0,0,DEFAULT_CHARSET,0,0,0,0,"Tahoma")); S(4); HGDIOBJ of=SelectObject(dc,f);
  S(5); OK(TextOutA(dc,1,1,"kill me now",11)); S(6); SIZE sz; OK(GetTextExtentPoint32A(dc,"abc",3,&sz));
  S(7); HRGN r1=mk(s,3,CreateRectRgn(0,0,30,30)), r2=mk(s,4,CreateEllipticRgn(5,5,50,50)); S(8); OK(CombineRgn(r1,r1,r2,RGN_XOR)); S(9); OK(FillRgn(dc,r1,GetStockObject(BLACK_BRUSH)));
  S(10); HDC dc2=mk(s,5,CreateCompatibleDC(dc)); S(11); HBITMAP bm2=mk(s,6,CreateCompatibleBitmap(dc,40,40)); S(12); SelectObject(dc2,bm2); S(13); OK(BitBlt(dc2,0,0,40,40,dc,0,0,SRCCOPY)); S(14); OK(StretchBlt(dc,0,0,60,60,dc2,0,0,40,40,SRCCOPY));
  S(15); BITMAPINFO bi={{sizeof(BITMAPINFOHEADER),16,16,1,32}}; DWORD px[256]; OK(GetDIBits(dc2,bm2,0,16,px,&bi,DIB_RGB_COLORS));
  S(16); DeleteDC(dc2); s->o[5]=0; S(17); DeleteObject(bm2); s->o[6]=0; S(18); DeleteObject(r1); s->o[3]=0; DeleteObject(r2); s->o[4]=0;
  S(19); SelectObject(dc,of); S(20); DeleteObject(f); s->o[2]=0; S(21); SelectObject(dc,ob); S(22); DeleteObject(bm); s->o[1]=0; S(23); DeleteDC(dc); s->o[0]=0; S(24); }
/* deletes what a killed thread left: the DCs first, an object that is selected into one cannot be deleted */
static long swept; static struct hs *sweep_s; static HANDLE sweep_go, sweep_done;
static DWORD WINAPI sweeper(void*a){ static const int order[7]={5,0,6,1,2,3,4};
  for(;;){ WaitForSingleObject(sweep_go,INFINITE);
    for(int t=0;t<6;t++) for(int j=0;j<7;j++){ int i=order[j]; HGDIOBJ h=sweep_s[t].o[i]; if(!h) continue; swept++; if(i==5||i==0) DeleteDC(h); else DeleteObject(h); }
    SetEvent(sweep_done); } }
static DWORD WINAPI hammer(void*a){ for(;;) work(a); }
static volatile LONG probe_n, quit, kills; static struct hs ps;   /* ps: the probe */
/* checks: one step each, on objects of its own */
static HDC mkdc(void){ HDC d=CreateCompatibleDC(0); SelectObject(d,CreateBitmap(64,64,1,32,0)); return d; }
static DWORD WINAPI c_heap(void*a){ HeapLock(GetProcessHeap()); HeapUnlock(GetProcessHeap()); return 0; }
static DWORD WINAPI c_loader(void*a){ GetModuleHandleA("gdi32.dll"); return 0; }
static DWORD WINAPI c_virtual(void*a){ void *p=VirtualAlloc(0,65536,MEM_COMMIT|MEM_RESERVE,PAGE_READWRITE); if(p){ *(volatile char*)p=1; VirtualFree(p,0,MEM_RELEASE); } return 0; }
static DWORD WINAPI c_malloc(void*a){ void *p=malloc(100); free(p); return 0; }
static DWORD WINAPI c_nop(void*a){ return 0; }
static DWORD WINAPI c_thread(void*a){ HANDLE t=CreateThread(0,0,c_nop,0,0,0); if(t) WaitForSingleObject(t,INFINITE); return 0; }
static DWORD WINAPI c_newdc(void*a){ DeleteDC(CreateCompatibleDC(0)); return 0; }
static DWORD WINAPI c_bitmap(void*a){ DeleteObject(CreateBitmap(8,8,1,32,0)); return 0; }
static DWORD WINAPI c_rgn(void*a){ HRGN r=CreateRectRgn(0,0,1,1), e=CreateEllipticRgn(0,0,9,9); CombineRgn(r,r,e,RGN_OR); DeleteObject(r); DeleteObject(e); return 0; }
static DWORD WINAPI c_delstock(void*a){ DeleteObject(GetStockObject(BLACK_BRUSH)); return 0; }
static DWORD WINAPI c_mkfont(void*a){ DeleteObject(CreateFontA(13,0,0,0,FW_NORMAL,0,0,0,DEFAULT_CHARSET,0,0,0,0,"Tahoma")); return 0; }
static DWORD WINAPI c_stockfont(void*a){ HDC d=mkdc(); SelectObject(d,GetStockObject(SYSTEM_FONT)); SIZE s; GetTextExtentPoint32A(d,"x",1,&s); return 0; }
static DWORD WINAPI c_newfont(void*a){ HDC d=mkdc(); HFONT f=CreateFontA(10+(int)(INT_PTR)a,0,0,0,FW_NORMAL,0,0,0,DEFAULT_CHARSET,0,0,0,0,"Tahoma"); SelectObject(d,f); SIZE s; GetTextExtentPoint32A(d,"x",1,&s); return 0; }
static DWORD WINAPI c_text(void*a){ HDC d=mkdc(); SelectObject(d,GetStockObject(SYSTEM_FONT)); TextOutA(d,0,0,"x",1); return 0; }
static DWORD WINAPI c_fill(void*a){ HDC d=mkdc(); HRGN r=CreateRectRgn(0,0,9,9); FillRgn(d,r,GetStockObject(BLACK_BRUSH)); return 0; }
static DWORD WINAPI c_blt(void*a){ HDC d=mkdc(), d2=CreateCompatibleDC(d); SelectObject(d2,CreateCompatibleBitmap(d,8,8)); BitBlt(d2,0,0,8,8,d,0,0,SRCCOPY); return 0; }
static DWORD WINAPI c_stretch(void*a){ HDC d=mkdc(), d2=mkdc(); StretchBlt(d,0,0,30,30,d2,0,0,8,8,SRCCOPY); return 0; }
static DWORD WINAPI c_dibits(void*a){ HDC d=CreateCompatibleDC(0); HBITMAP b=CreateBitmap(16,16,1,32,0); BITMAPINFO bi={{sizeof(BITMAPINFOHEADER),16,16,1,32}}; DWORD px[256]; GetDIBits(d,b,0,16,px,&bi,DIB_RGB_COLORS); return 0; }
static HDC pre[8];
typedef HDC (WINAPI *ccdc_t)(HDC);
static DWORD WINAPI c_ntccdc(void*a){ ccdc_t f=(ccdc_t)GetProcAddress(GetModuleHandleA("win32u.dll"),"NtGdiCreateCompatibleDC"); if(!f) return 0; f(0); return 0; }
static DWORD WINAPI c_savedc(void*a){ SaveDC(pre[0]); return 0; }
static DWORD WINAPI c_pre_stockfont(void*a){ SelectObject(pre[1],GetStockObject(SYSTEM_FONT)); SIZE s; GetTextExtentPoint32A(pre[1],"x",1,&s); return 0; }
static DWORD WINAPI c_pre_newfont(void*a){ HFONT f=CreateFontA(61,0,0,0,FW_BOLD,0,0,0,DEFAULT_CHARSET,0,0,0,0,"Tahoma"); SelectObject(pre[2],f); SIZE s; GetTextExtentPoint32A(pre[2],"x",1,&s); return 0; }
static DWORD WINAPI c_pre_blt(void*a){ BitBlt(pre[3],0,0,8,8,pre[4],0,0,SRCCOPY); return 0; }
static DWORD WINAPI c_pre_text(void*a){ TextOutA(pre[5],0,0,"x",1); return 0; }
static DWORD WINAPI c_caps(void*a){ GetDeviceCaps(pre[6],HORZSIZE); return 0; }
static DWORD WINAPI c_caps2(void*a){ GetDeviceCaps(pre[7],BITSPIXEL); return 0; }
static struct { LPTHREAD_START_ROUTINE f; void *a; const char *n; } chk[]={{c_heap,0,"HeapLock(process heap)"},{c_virtual,0,"VirtualAlloc"},{c_loader,0,"GetModuleHandle (the loader's lock)"},{c_caps,0,"made DC: GetDeviceCaps(HORZSIZE) (winemac device lock)"},{c_caps2,0,"made DC: GetDeviceCaps(BITSPIXEL) (no winemac lock)"},{c_ntccdc,0,"win32u NtGdiCreateCompatibleDC(0) direct"},{c_savedc,0,"SaveDC on a made DC (DC_ATTR alloc)"},{c_pre_stockfont,0,"made DC: stock font extent"},{c_pre_newfont,0,"made DC: new font extent"},{c_pre_blt,0,"made DCs: BitBlt"},{c_pre_text,0,"made DC: TextOut"},{c_malloc,0,"crt malloc"},{c_thread,0,"a new thread starts"},{c_newdc,0,"CreateCompatibleDC"},{c_bitmap,0,"CreateBitmap"},{c_rgn,0,"regions"},{c_delstock,0,"DeleteObject(stock)"},{c_mkfont,0,"CreateFont (no select)"},{c_stockfont,0,"text extent, stock font"},{c_newfont,(void*)3,"text extent, font size 13"},{c_newfont,(void*)47,"text extent, font size 57 (never used)"},{c_text,0,"TextOut, stock font"},{c_fill,0,"FillRgn"},{c_blt,0,"BitBlt"},{c_stretch,0,"StretchBlt"},{c_dibits,0,"GetDIBits"}};
#define NCHK ((int)(sizeof chk/sizeof *chk))
#define NSTEP ((int)(sizeof stepname/sizeof *stepname))
static HANDLE chk_go[NCHK], chk_done[NCHK];
static DWORD own[NCHK+4]; static int nown;   /* the threads of the test that stay alive: main, the probe, the sweeper, the checks (and the holder of control 3) */
/* once threads are killed, printing goes around stdio: a format into a buffer on the stack and one write */
static void raw(const char *f,...){ char b[700]; va_list a; DWORD w; va_start(a,f); int n=vsnprintf(b,sizeof b,f,a); va_end(a);
  if(n<0||n>=(int)sizeof b) n=(int)sizeof b-1;
  WriteFile(GetStdHandle(STD_OUTPUT_HANDLE),b,n,&w,0); }
static DWORD WINAPI chk_thread(void*a){ int i=(int)(INT_PTR)a; WaitForSingleObject(chk_go[i],INFINITE); chk[i].f(chk[i].a); SetEvent(chk_done[i]); return 0; }
static void chk_make(void){ for(int i=0;i<NCHK;i++){ chk_go[i]=CreateEventA(0,0,0,0); chk_done[i]=CreateEventA(0,1,0,0);
    if(!chk_go[i]||!chk_done[i]||!CreateThread(0,0,chk_thread,(void*)(INT_PTR)i,0,&own[nown++])){ printf("FAIL setup: no check thread %d (%lu)\n",i,GetLastError()); TerminateProcess(GetCurrentProcess(),4); } } }
/* where the process heap keeps its lock, found by taking it once: RTL_CRITICAL_SECTION is DebugInfo (pointer), LockCount,
   RecursionCount, OwningThread (pointer-sized), so the owner sits pointer size + 8 bytes into the lock, the recursion
   count 4 bytes before it and the lock count 8 bytes before it (-1 = free), on 32 and 64 bit (as in
   arm64-kill-unixcall.c). heap_owner_off 0: not found, and then nothing is read from it */
static int heap_owner_off;
static DWORD heap_owner(void){ return (DWORD)*(volatile ULONG_PTR*)((unsigned char*)GetProcessHeap()+heap_owner_off); }
static LONG heap_count(void){ return *(volatile LONG*)((unsigned char*)GetProcessHeap()+heap_owner_off-8); }
static void heap_owner_find(void){ unsigned char *hb=(unsigned char*)GetProcessHeap(); int ps=(int)sizeof(void*), c[8], n=0;
  if(!HeapLock(hb)) return;
  for(int o=ps+8;o<4096&&n<8;o+=ps) if(*(ULONG_PTR*)(hb+o)==(ULONG_PTR)GetCurrentThreadId() && *(LONG*)(hb+o-4)==1 && *(LONG*)(hb+o-8)==0) c[n++]=o;
  HeapUnlock(hb);
  for(int i=0;i<n&&!heap_owner_off;i++) if(!*(ULONG_PTR*)(hb+c[i]) && *(LONG*)(hb+c[i]-8)==-1) heap_owner_off=c[i]; }   /* free again: no owner, count -1 */
/* ends the run as not judged when a thread that is gone still owns the process heap's lock. ids: threads that have
   ended and whose handles are still open */
static void heap_left(const DWORD *ids,int n,long k){ DWORD o=heap_owner_off?heap_owner():0;
  for(int i=0;o&&i<n;i++) if(ids[i]==o){ raw("gdikill: not judged: a killed thread left the process heap's lock owned, as on Windows (%ld kills before it); exit with 43\n",k); TerminateProcess(GetCurrentProcess(),43); } }
/* a hang: says what is stuck and ends the run as failed. Every killed thread was looked at by heap_left before */
static void hang(const char *what,long r,long k,DWORD t0){
  raw("hang: %s (round %ld, %ld kills, %lu s)\n  probe is in: %s\n",what,r,k,(GetTickCount()-t0)/1000,stepname[ps.st]);
  for(int i=0;i<NCHK;i++) SetEvent(chk_go[i]);
  WaitForMultipleObjects(NCHK,chk_done,TRUE,3000);
  for(int i=0;i<NCHK;i++) raw("  %s: %s\n",chk[i].n,WaitForSingleObject(chk_done[i],0)?"stuck":"ok");
  if(!heap_owner_off) raw("  the process heap's lock: not found in the heap's first 4 KiB\n");
  else { DWORD o=heap_owner(); int mine=0; for(int i=0;i<nown;i++) if(own[i]==o) mine=1;
    if(o) raw("  the process heap's lock: owned by thread %lu, %s\n",o,mine?"a thread of this test that is alive":"a thread of this round or one the test does not know");
    else raw("  the process heap's lock: no owner, lock count %ld (-1 = free)\n",(long)heap_count()); }
  raw("FAIL hang: %s, and no killed thread owns the process heap's lock (see the list)\n",what); TerminateProcess(GetCurrentProcess(),3); }
static volatile LONG held, ctl;   /* the controls 2 and 3: the holder has the heap's lock; from then on the probe asks for it too */
static int nosweep;                /* control 4: what the killed threads left stays */
static DWORD WINAPI holder(void*a){ HeapLock(GetProcessHeap()); held=1; Sleep(INFINITE); return 0; }
static DWORD WINAPI probe(void*a){ while(!quit){ work(&ps); if(ctl) c_heap(0);
    if(ps.bad){ long k=kills;
      if(nosweep){ raw("control ok: without the sweep the probe saw a call fail after %ld kills: %s\n",k,stepname[ps.bad-1]); TerminateProcess(GetCurrentProcess(),0); }
      raw("FAIL a GDI call of the probe failed after %ld kills: %s (is the handle table full?)\n",k,stepname[ps.bad-1]); TerminateProcess(GetCurrentProcess(),8); }
    InterlockedIncrement(&probe_n); } return 0; }
int main(int c,char**v){ setvbuf(stdout,0,_IONBF,0); SetErrorMode(3); long want=c>1?atol(v[1]):18000; double ceil=c>2?atof(v[2]):300; int ks=c>3?atoi(v[3]):1;
  static long kstep[NSTEP];
  for(int i=0;i<8;i++){ pre[i]=CreateCompatibleDC(0); SelectObject(pre[i],CreateBitmap(64,64,1,32,0)); }
  own[nown++]=GetCurrentThreadId(); heap_owner_find(); chk_make();
  sweep_go=CreateEventA(0,0,0,0); sweep_done=CreateEventA(0,0,0,0);
  if(!sweep_go||!sweep_done||!CreateThread(0,0,sweeper,0,0,&own[nown++])){ printf("FAIL setup: no sweeper (%lu)\n",GetLastError()); TerminateProcess(GetCurrentProcess(),4); }
  int suspend=ks>0, holdctl=ks==2||ks==3, holdkill=ks==2; nosweep=ks==4;   /* kstyle, read here only */
  { DWORD w0=GetTickCount(); work(&ps); if(ps.bad){ printf("FAIL setup: a GDI call failed before any kill: %s\n",stepname[ps.bad-1]); TerminateProcess(GetCurrentProcess(),4); }
    printf("warm-up %lu ms; target %ld kills, ceiling %.0f s; the heap lock's owner is at +0x%x\n",GetTickCount()-w0,want,ceil,heap_owner_off); }
  HANDLE pr=CreateThread(0,0,probe,0,0,&own[nown++]); DWORD t0=GetTickCount(); long r=0,k=0;
  while(k<want){ if(GetTickCount()-t0>ceil*1000){ raw("CEILING: %ld of %ld kills in %lu s (%ld rounds), not a pass\n",k,want,(GetTickCount()-t0)/1000,r); TerminateProcess(GetCurrentProcess(),5); }
    HANDLE h[7]; DWORD id[7]; int nh=6; struct hs s[6]; memset(s,0,sizeof s); for(int i=0;i<6;i++) s[i].st=-1;
    for(int i=0;i<6;i++){ h[i]=CreateThread(0,0,hammer,&s[i],0,&id[i]); if(!h[i]){ raw("FAIL CreateThread %lu after %ld kills\n",GetLastError(),k); TerminateProcess(GetCurrentProcess(),4);} }
    /* kill only threads that are at their GDI work: one killed while it starts leaves the loader's lock owned on Windows too */
    for(DWORD w=GetTickCount(); (s[0].st|s[1].st|s[2].st|s[3].st|s[4].st|s[5].st)<0; Sleep(0)) if(GetTickCount()-w>5000) hang("new threads do not start",r,k,t0);
    Sleep(1+r%3);
    for(int i=0;i<6;i++){ if(suspend && rnd()%2) SuspendThread(h[i]); TerminateThread(h[i],9); k++; }
    kills=k;
    if(holdctl&&!ctl){   /* controls 2 and 3, once: a thread that holds the heap's lock is killed with this round's (2) or stays
                                   (3). It gets 5 s to take the lock: one of this round's may have left it, and heap_left says so below */
      h[6]=CreateThread(0,0,holder,0,0,&id[6]); if(!h[6]){ raw("FAIL CreateThread %lu for the control\n",GetLastError()); TerminateProcess(GetCurrentProcess(),4); }
      for(DWORD w=GetTickCount(); !held&&GetTickCount()-w<5000; ) Sleep(1);
      ctl=1; if(holdkill){ TerminateThread(h[6],9); nh=7; } else own[nown++]=id[6]; }
    for(int i=0;i<nh;i++){ if(WaitForSingleObject(h[i],10000)){ raw("FAIL killed thread did not end (round %ld)\n",r); TerminateProcess(GetCurrentProcess(),2);}
      if(i<6) kstep[s[i].st]++; }
    heap_left(id,nh,k);
    if(!nosweep){ sweep_s=s; SetEvent(sweep_go); if(WaitForSingleObject(sweep_done,5000)) hang("deleting what the killed threads left stopped",r,k,t0); }
    for(int i=0;i<nh;i++) CloseHandle(h[i]);
    LONG p=probe_n; DWORD w=GetTickCount(); while(probe_n==p){ if(GetTickCount()-w>5000) hang("the GDI probe stopped",r,k,t0); Sleep(1); }
    r++; }
  if(nosweep){ raw("FAIL control: %ld kills without the sweep and the probe saw no call fail\n",k); TerminateProcess(GetCurrentProcess(),7); }
  quit=1; WaitForSingleObject(pr,5000);
  int ns=0, hl=0; char hist[300]; for(int i=0;i<NSTEP;i++){ ns+=kstep[i]>0; hl+=snprintf(hist+hl,sizeof hist-hl," %ld",kstep[i]); }
  raw("kills by the step the thread was in:%s\n%ld objects of killed threads deleted (%ld.%ld per kill)\n",hist,swept,k?swept/k:0,k?swept*10/k%10:0);
  /* kills that all land in the same few steps would test only those */
  if(k>=1000&&ns<NSTEP/3){ raw("FAIL the kills landed in %d of the %d steps only\n",ns,NSTEP); TerminateProcess(GetCurrentProcess(),6); }
  raw("ok %ld kills, %ld rounds, %lu s, probe %ld, kills in %d of the %d steps\n",k,r,(GetTickCount()-t0)/1000,(long)probe_n,ns,NSTEP); TerminateProcess(GetCurrentProcess(),0); return 0; }
