# A page is made read-only while a thread on another CPU stores to it. Once VirtualProtect has returned, no store may arrive any more.
# The second round runs the thread with an SSE exception unmasked: the engine leaves such a thread to TCG, which has its own copy of the mapping.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\protect"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
'#include <windows.h>
#include <xmmintrin.h>
#include <stdio.h>
#include <stdlib.h>
volatile long *page, writable, quit; unsigned csr;
static void store(){ __try { for(;;) ++*page; } __except(1) {} }
DWORD WINAPI writer(void*){ _mm_setcsr(csr); while(!quit){ while(!writable && !quit) YieldProcessor(); if(!quit) store(); } return 0; }
int main(int, char **a){ csr=strtoul(a[1],0,16); int rounds=0, late=0; DWORD old; ULONGLONG end=GetTickCount64()+12000;
  page=(long*)VirtualAlloc(0,4096,MEM_COMMIT|MEM_RESERVE,PAGE_READWRITE); HANDLE t=CreateThread(0,0,writer,0,0,0);
  while(GetTickCount64()<end){ long was=*page; writable=1; while(*page==was) YieldProcessor(); for(int i=0;i<2000;i++) YieldProcessor();
    writable=0; VirtualProtect((void*)page,4096,PAGE_READONLY,&old); long now=*page; for(int i=0;i<2000;i++) YieldProcessor(); if(*page!=now) late++; rounds++;
    VirtualProtect((void*)page,4096,PAGE_READWRITE,&old); }
  printf("%d of %d rounds had stores after the call\n",late,rounds); fflush(stdout); quit=1; ExitProcess(0); }'|Set-Content p.cpp -Encoding ascii
"@call `"$vc`" >nul`r`n@cl /nologo /O2 p.cpp >log.txt 2>&1"|Set-Content p.cmd -Encoding ascii; cmd /c p.cmd
if(!(Test-Path p.exe)){ Send "FAILED: $(Get-Content log.txt)" } else { Send ("in the engine: {0}`non TCG: {1}" -f (.\p.exe 1f80),(.\p.exe 1d80)) }
