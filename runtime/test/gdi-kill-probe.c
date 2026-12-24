/* gdi-kill-probe (g7b) [kills] [ceiling seconds] [kstyle]: threads doing GDI work on memory DCs (no window: bitmaps, fonts, text,
   blits, regions) are killed every 1-3 ms, half suspended first. A probe thread doing the same work must keep going:
   if a killed thread took a lock with it, the probe stops. The verdict does not depend on speed: it passes only after
   the given number of kills (default 18000); if the ceiling comes first it says so and does not pass. On a hang it
   prints the step the probe is stuck in and runs each step once on its own objects, in its own thread. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
static unsigned rnd(void){ static LONG s=4242; return (unsigned)InterlockedExchangeAdd(&s,0x9E3779B9)*2654435761u>>8; }
static const char *stepname[]={"CreateCompatibleDC","CreateBitmap","SelectObject(bitmap)","CreateFont","SelectObject(font)","TextOut","GetTextExtentPoint32","CreateRectRgn/EllipticRgn","CombineRgn","FillRgn","CreateCompatibleDC(dc)","CreateCompatibleBitmap","SelectObject(bm2)","BitBlt","StretchBlt","GetDIBits","DeleteDC(dc2)","DeleteObject(bm2)","DeleteObject(rgns)","SelectObject(old font)","DeleteObject(font)","SelectObject(old bm)","DeleteObject(bm)","DeleteDC","done"};
static void work(volatile LONG *st){
#define S(n) (*st=(n))
  S(0); HDC dc=CreateCompatibleDC(0); S(1); HBITMAP bm=CreateBitmap(64+rnd()%64,64,1,32,0); S(2); HGDIOBJ ob=SelectObject(dc,bm);
  S(3); HFONT f=CreateFontA(10+rnd()%20,0,0,0,FW_NORMAL,0,0,0,DEFAULT_CHARSET,0,0,0,0,"Tahoma"); S(4); HGDIOBJ of=SelectObject(dc,f);
  S(5); TextOutA(dc,1,1,"kill me now",11); S(6); SIZE sz; GetTextExtentPoint32A(dc,"abc",3,&sz);
  S(7); HRGN r1=CreateRectRgn(0,0,30,30), r2=CreateEllipticRgn(5,5,50,50); S(8); CombineRgn(r1,r1,r2,RGN_XOR); S(9); FillRgn(dc,r1,GetStockObject(BLACK_BRUSH));
  S(10); HDC dc2=CreateCompatibleDC(dc); S(11); HBITMAP bm2=CreateCompatibleBitmap(dc,40,40); S(12); SelectObject(dc2,bm2); S(13); BitBlt(dc2,0,0,40,40,dc,0,0,SRCCOPY); S(14); StretchBlt(dc,0,0,60,60,dc2,0,0,40,40,SRCCOPY);
  S(15); BITMAPINFO bi={{sizeof(BITMAPINFOHEADER),16,16,1,32}}; DWORD px[256]; GetDIBits(dc2,bm2,0,16,px,&bi,DIB_RGB_COLORS);
  S(16); DeleteDC(dc2); S(17); DeleteObject(bm2); S(18); DeleteObject(r1); DeleteObject(r2); S(19); SelectObject(dc,of); S(20); DeleteObject(f); S(21); SelectObject(dc,ob); S(22); DeleteObject(bm); S(23); DeleteDC(dc); S(24); }
static DWORD WINAPI hammer(void*a){ volatile LONG st; for(;;) work(&st); }
static volatile LONG probe_n, quit, probe_st;
/* checks: one step each, on objects of its own */
static HDC mkdc(void){ HDC d=CreateCompatibleDC(0); SelectObject(d,CreateBitmap(64,64,1,32,0)); return d; }
static DWORD WINAPI c_heap(void*a){ HeapLock(GetProcessHeap()); HeapUnlock(GetProcessHeap()); return 0; }
static DWORD WINAPI c_malloc(void*a){ void *p=malloc(100); free(p); return 0; }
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
static void why(void){
  struct { LPTHREAD_START_ROUTINE f; void *a; const char *n; } c[]={{c_caps,0,"made DC: GetDeviceCaps(HORZSIZE) (winemac device lock)"},{c_caps2,0,"made DC: GetDeviceCaps(BITSPIXEL) (no winemac lock)"},{c_ntccdc,0,"win32u NtGdiCreateCompatibleDC(0) direct"},{c_savedc,0,"SaveDC on a made DC (DC_ATTR alloc)"},{c_pre_stockfont,0,"made DC: stock font extent"},{c_pre_newfont,0,"made DC: new font extent"},{c_pre_blt,0,"made DCs: BitBlt"},{c_pre_text,0,"made DC: TextOut"},{c_heap,0,"HeapLock(process heap)"},{c_malloc,0,"crt malloc"},{c_newdc,0,"CreateCompatibleDC"},{c_bitmap,0,"CreateBitmap"},{c_rgn,0,"regions"},{c_delstock,0,"DeleteObject(stock)"},{c_mkfont,0,"CreateFont (no select)"},{c_stockfont,0,"text extent, stock font"},{c_newfont,(void*)3,"text extent, font size 13"},{c_newfont,(void*)47,"text extent, font size 57 (never used)"},{c_text,0,"TextOut, stock font"},{c_fill,0,"FillRgn"},{c_blt,0,"BitBlt"},{c_stretch,0,"StretchBlt"},{c_dibits,0,"GetDIBits"}};
  printf("  probe is in: %s\n",stepname[probe_st]);
  for(int i=0;i<(int)(sizeof c/sizeof *c);i++){ HANDLE t=CreateThread(0,0,c[i].f,c[i].a,0,0); printf("  %s: %s\n",c[i].n,t?(WaitForSingleObject(t,2000)?"stuck":"ok"):"no thread"); } }
static DWORD WINAPI probe(void*a){ while(!quit){ work(&probe_st); InterlockedIncrement(&probe_n); } return 0; }
int main(int c,char**v){ setvbuf(stdout,0,_IONBF,0); SetErrorMode(3); long want=c>1?atol(v[1]):18000; double ceil=c>2?atof(v[2]):300; int ks=c>3?atoi(v[3]):1;
  for(int i=0;i<8;i++){ pre[i]=CreateCompatibleDC(0); SelectObject(pre[i],CreateBitmap(64,64,1,32,0)); }
  { DWORD w0=GetTickCount(); work(&probe_st); printf("warm-up %lu ms; target %ld kills, ceiling %.0f s\n",GetTickCount()-w0,want,ceil); }
  HANDLE pr=CreateThread(0,0,probe,0,0,0); DWORD t0=GetTickCount(); long r=0,k=0;
  while(k<want){ if(GetTickCount()-t0>ceil*1000){ printf("CEILING: %ld of %ld kills in %.0f s (%ld rounds), not a pass\n",k,want,ceil,r); TerminateProcess(GetCurrentProcess(),5); }
    HANDLE h[6]; for(int i=0;i<6;i++){ h[i]=CreateThread(0,0,hammer,0,0,0); if(!h[i]){ printf("FAIL CreateThread %lu after %ld kills\n",GetLastError(),k); TerminateProcess(GetCurrentProcess(),4);} } Sleep(1+r%3);
    for(int i=0;i<6;i++){ if(ks && rnd()%2) SuspendThread(h[i]); TerminateThread(h[i],9); k++; }
    for(int i=0;i<6;i++){ if(WaitForSingleObject(h[i],10000)){ printf("FAIL killed thread did not end (round %ld)\n",r); TerminateProcess(GetCurrentProcess(),2);} CloseHandle(h[i]); }
    LONG p=probe_n; DWORD w=GetTickCount(); while(probe_n==p){ if(GetTickCount()-w>5000){ printf("FAIL hang: the GDI probe stopped (round %ld, %ld kills, %.0f s)\n",r,k,(GetTickCount()-t0)/1000.0); why(); TerminateProcess(GetCurrentProcess(),3);} Sleep(1); }
    r++; }
  quit=1; WaitForSingleObject(pr,5000); printf("ok %ld kills, %ld rounds, %.0f s, probe %ld\n",k,r,(GetTickCount()-t0)/1000.0,probe_n); TerminateProcess(GetCurrentProcess(),0); return 0; }
