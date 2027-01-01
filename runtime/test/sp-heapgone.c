/* sp-heapgone: a 32-bit program whose 64-bit heap was left locked by a thread that is gone still has to end.
 *
 * i686-w64-mingw32-gcc -o sp-heapgone32.exe sp-heapgone.c; x86_64-w64-mingw32-gcc -o sp-heapgone.exe sp-heapgone.c
 * usage: sp-heapgone.exe sp-heapgone32.exe. The 64-bit one writes the lock into the heap of the other one, where it is
 * has to fit the Wine (struct heap in dlls/ntdll/heap.c): "lock -1 rec 0" says that it does.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#ifndef _WIN64
volatile LONG flag; int main(void){ printf("%p\n",&flag); fflush(stdout); while(!flag); ExitProcess(3); }
#else
typedef LONG (WINAPI *qip)(HANDLE,int,void*,ULONG,ULONG*);
int main(int c,char**v)
{
    STARTUPINFOA si={sizeof si}; PROCESS_INFORMATION pi; HANDLE r,w; SECURITY_ATTRIBUTES sa={sizeof sa,0,1}; char b[64]={0}; DWORD n,code=0,t; ULONG_PTR pbi[6],heap,a; LONG one=1;
    struct { void*dbg; LONG lock,rec; HANDLE owner,sem; ULONG_PTR spin; } cs;
    CreatePipe(&r,&w,&sa,0); si.dwFlags=STARTF_USESTDHANDLES; si.hStdOutput=w; si.hStdError=w;
    if(!CreateProcessA(0,v[1],0,0,1,0,0,0,&si,&pi)) return 9;
    ReadFile(r,b,63,&n,0); a=strtoull(b,0,16);
    ((qip)GetProcAddress(GetModuleHandleA("ntdll"),"NtQueryInformationProcess"))(pi.hProcess,0,pbi,sizeof pbi,0);
    ReadProcessMemory(pi.hProcess,(void*)(pbi[1]+0x30),&heap,8,0); heap+=0xd0  /* struct heap, cs */;
    ReadProcessMemory(pi.hProcess,(void*)heap,&cs,sizeof cs,0); printf("lock %ld rec %ld\n",cs.lock,cs.rec);
    cs.lock=0; cs.rec=1; cs.owner=(HANDLE)0x7777; WriteProcessMemory(pi.hProcess,(void*)heap,&cs,sizeof cs,0);
    t=GetTickCount(); WriteProcessMemory(pi.hProcess,(void*)a,&one,4,0);
    n=WaitForSingleObject(pi.hProcess,15000); GetExitCodeProcess(pi.hProcess,&code); printf("%s code %lu after %lu ms\n",n?"HANGS":"ends",code,GetTickCount()-t); TerminateProcess(pi.hProcess,1); return n!=0;
}
#endif
