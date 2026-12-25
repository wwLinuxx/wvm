#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <time.h>
#include <signal.h>
#include <immintrin.h>
#ifndef SECS
#define SECS 8
#endif
static volatile int stop_; static volatile uint64_t bad[8], runs[8]; static volatile int shown;
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
static void rep(const char*w,int r,uint64_t a,uint64_t b,uint64_t c,uint64_t d){ if(__sync_fetch_and_add(&shown,1)<24) printf("  %s reg=%d hi/lo %016llx %016llx %016llx %016llx\n",w,r,(unsigned long long)a,(unsigned long long)b,(unsigned long long)c,(unsigned long long)d);}
#define LD16 "vmovdqu 0(%[a]),%%ymm0;vmovdqu 32(%[a]),%%ymm1;vmovdqu 64(%[a]),%%ymm2;vmovdqu 96(%[a]),%%ymm3;vmovdqu 128(%[a]),%%ymm4;vmovdqu 160(%[a]),%%ymm5;vmovdqu 192(%[a]),%%ymm6;vmovdqu 224(%[a]),%%ymm7;vmovdqu 256(%[a]),%%ymm8;vmovdqu 288(%[a]),%%ymm9;vmovdqu 320(%[a]),%%ymm10;vmovdqu 352(%[a]),%%ymm11;vmovdqu 384(%[a]),%%ymm12;vmovdqu 416(%[a]),%%ymm13;vmovdqu 448(%[a]),%%ymm14;vmovdqu 480(%[a]),%%ymm15;"
#define ST16 "vmovdqu %%ymm0,0(%[b]);vmovdqu %%ymm1,32(%[b]);vmovdqu %%ymm2,64(%[b]);vmovdqu %%ymm3,96(%[b]);vmovdqu %%ymm4,128(%[b]);vmovdqu %%ymm5,160(%[b]);vmovdqu %%ymm6,192(%[b]);vmovdqu %%ymm7,224(%[b]);vmovdqu %%ymm8,256(%[b]);vmovdqu %%ymm9,288(%[b]);vmovdqu %%ymm10,320(%[b]);vmovdqu %%ymm11,352(%[b]);vmovdqu %%ymm12,384(%[b]);vmovdqu %%ymm13,416(%[b]);vmovdqu %%ymm14,448(%[b]);vmovdqu %%ymm15,480(%[b]);"
#define CLB "xmm0","xmm1","xmm2","xmm3","xmm4","xmm5","xmm6","xmm7","xmm8","xmm9","xmm10","xmm11","xmm12","xmm13","xmm14","xmm15","memory","cc"
static void fill(uint64_t*p,int n,uint64_t s){for(int i=0;i<n;i++){s=s*6364136223846793005ULL+1442695040888963407ULL;p[i]=s^(s>>29);}}
/* 0: hold 16 ymm over a spin, compare. 1: same, then vzeroupper + spin, highs must be zero and lows intact */
static void hold(int k,uint64_t seed,long spin){ uint64_t a[64] __attribute__((aligned(32))),b[64] __attribute__((aligned(32))); fill(a,64,seed); long n=spin;
  if(k==0){ asm volatile(LD16 "1: dec %[n]; jnz 1b;" ST16 "vzeroupper":[n]"+r"(n):[a]"r"(a),[b]"r"(b):CLB); }
  else { asm volatile(LD16 "vzeroupper; 1: dec %[n]; jnz 1b;" ST16 "vzeroupper":[n]"+r"(n):[a]"r"(a),[b]"r"(b):CLB); }
  runs[k]++; for(int r=0;r<16;r++){ uint64_t h0=k?0:a[r*4+2],h1=k?0:a[r*4+3]; if(b[r*4]!=a[r*4]||b[r*4+1]!=a[r*4+1]||b[r*4+2]!=h0||b[r*4+3]!=h1){__sync_fetch_and_add(&bad[k],1);rep(k?"zeroupper":"hold",r,b[r*4+3],b[r*4+2],b[r*4+1],b[r*4]);break;} } }
/* 2: a loop doing vzeroupper / 256-bit work on every round with a running checksum kept in registers */
static void mix(uint64_t seed,long n){ uint64_t a[8] __attribute__((aligned(32)));fill(a,8,seed); uint64_t c[4],d[4]; memcpy(c,a,32);memcpy(d,a+4,32); uint64_t save[4],save2[4]; memcpy(save,a,32); memcpy(save2,a+4,32);
  for(long i=0;i<n;i++){ asm volatile("vmovdqu (%[p]),%%ymm2; vmovdqu (%[q]),%%ymm8; vpaddq %%ymm8,%%ymm2,%%ymm3; vpxor %%ymm3,%%ymm8,%%ymm9; vmovdqu %%ymm3,(%[p]); vmovdqu %%ymm9,(%[q]); vzeroupper"::[p]"r"(save),[q]"r"(save2):CLB);
    for(int j=0;j<4;j++){uint64_t x=c[j]+d[j];d[j]^=x;c[j]=x;} }
  runs[2]++; if(memcmp(save,c,32)||memcmp(save2,d,32)){__sync_fetch_and_add(&bad[2],1);rep("mix",0,save[3],save[2],save[1],save[0]);} }
/* 3: AVX copy and scan through fresh pages (page faults inside vector code) */
__attribute__((noinline)) static void cpy(char*d,const char*s,size_t n){ size_t i=0; for(;i+128<=n;i+=128){__m256i a=_mm256_loadu_si256((void*)(s+i)),b=_mm256_loadu_si256((void*)(s+i+32)),c=_mm256_loadu_si256((void*)(s+i+64)),e=_mm256_loadu_si256((void*)(s+i+96));_mm256_storeu_si256((void*)(d+i),a);_mm256_storeu_si256((void*)(d+i+32),b);_mm256_storeu_si256((void*)(d+i+64),c);_mm256_storeu_si256((void*)(d+i+96),e);} for(;i<n;i++)d[i]=s[i]; _mm256_zeroupper(); }
__attribute__((noinline)) static size_t scan(const char*s,char ch,size_t n){ __m256i k=_mm256_set1_epi8(ch); size_t i=0; for(;i+32<=n;i+=32){unsigned m=_mm256_movemask_epi8(_mm256_cmpeq_epi8(k,_mm256_loadu_si256((void*)(s+i)))); if(m){_mm256_zeroupper();return i+__builtin_ctz(m);}} for(;i<n;i++)if(s[i]==ch){_mm256_zeroupper();return i;} _mm256_zeroupper(); return n; }
static void pages(uint64_t seed){ size_t n=40000+(seed%60000); char*s=mmap(0,1<<18,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0),*d=mmap(0,1<<18,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); unsigned o=seed%61,p=(seed>>8)%61; uint64_t x=seed; for(size_t i=0;i<n;i++){x=x*1103515245+12345;s[o+i]=(char)((x>>16)%251);} size_t at=(seed>>16)%n; s[o+at]=(char)254;
  cpy(d+p,s+o,n); size_t f=scan(d+p,(char)254,n); runs[3]++; if(f!=at||memcmp(d+p,s+o,n)){__sync_fetch_and_add(&bad[3],1);rep("pages",(int)f,at,n,0,0);} munmap(s,1<<18);munmap(d,1<<18); }
/* 4: XSAVE right after VZEROUPPER, with a trap in between to spill state; 5: XSAVE/XRSTOR round trip */
static void xs(int k,uint64_t seed){ static __thread uint8_t ar[1024] __attribute__((aligned(64))); uint64_t a[64] __attribute__((aligned(32))),b[64] __attribute__((aligned(32))); fill(a,64,seed); memset(ar,0,sizeof ar);
  if(k==4){ asm volatile(LD16 "mov $39,%%eax; syscall; vzeroupper; mov $7,%%eax; xor %%edx,%%edx; xsave (%[x]); " :: [a]"r"(a),[b]"r"(b),[x]"r"(ar):"rax","rdx","rcx","r11",CLB); runs[4]++; uint64_t*h=(uint64_t*)(ar+576); uint64_t bv=*(uint64_t*)(ar+512); if(bv&4) for(int i=0;i<32;i++) if(h[i]){__sync_fetch_and_add(&bad[4],1);rep("xsave-after-vzeroupper",i/2,h[i],bv,0,0);break;} }
  else { asm volatile(LD16 "mov $7,%%eax; xor %%edx,%%edx; xsave (%[x]); vzeroall; mov $39,%%eax; syscall; mov $7,%%eax; xor %%edx,%%edx; xrstor (%[x]);" ST16 "vzeroupper" :: [a]"r"(a),[b]"r"(b),[x]"r"(ar):"rax","rdx","rcx","r11",CLB); runs[5]++; if(memcmp(a,b,512)){__sync_fetch_and_add(&bad[5],1);for(int i=0;i<64;i++)if(a[i]!=b[i]){rep("xrstor",i/4,b[i],a[i],i&3,0);break;}} } }
static void*work(void*v){ uint64_t s=(uintptr_t)v*0x9E3779B97F4A7C15ULL; while(!stop_){ fill(&s,1,s); hold(0,s,200000+s%3000000); hold(1,s,200000+s%3000000); for(int i=0;i<20;i++)hold(i&1,s+i,s%5000+1); mix(s,20000+s%50000); for(int i=0;i<4;i++)pages(s+i*7919); for(int i=0;i<50;i++){xs(4,s+i);xs(5,s+i);} } return 0; }
int main(void){ mount("proc","/proc","proc",0,0); long nc=sysconf(_SC_NPROCESSORS_ONLN); int nt=nc*3; pthread_t t[64]; double t0=now(); for(int i=0;i<nt;i++)pthread_create(t+i,0,work,(void*)(uintptr_t)(i+1)); while(now()-t0<SECS)usleep(100000); stop_=1; for(int i=0;i<nt;i++)pthread_join(t[i],0);
 const char*nm[]={"hold","zeroupper","mix","pages","xsave-vz","xrstor"}; printf("RESULT cpus=%ld:",nc); for(int i=0;i<6;i++)printf(" %s=%llu/%llu",nm[i],(unsigned long long)bad[i],(unsigned long long)runs[i]); printf("\n"); fflush(stdout); sync(); reboot(RB_POWER_OFF); return 0; }
