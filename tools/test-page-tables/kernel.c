// A small 64-bit kernel for QEMU's -kernel, started by tools/test-page-tables.sh.
//
// Some instructions run on QEMU's TCG, the rest in the engine, and each of the two has its own copy of the page tables. A mapping that one CPU changes on
// TCG has to be gone for the CPUs in the engine as soon as they flush it, and the other way round. When it was not, Windows hung or stopped with a blue
// screen: a kernel stack was mapped to the page that had been there before. The other way to lose a stack page was the accessed bit, further down.
//
// Every frame holds a number that says which frame it is, so a read through an old mapping shows.
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32; typedef unsigned long long u64;
#define KVA 0xffffffff80000000ULL
#define APIC ((volatile u32 *)0xfffffffffee00000ULL)
#define P2V(p) ((volatile u64 *)(KVA + (p)))
#define REGION 0xffff800000000000ULL
__asm__(
".text\n.code32\n.globl _start\n_start:\n"
".set BASE, 0x100000\n"
".align 4\nmbh: .long 0x1BADB002, 0x00010000, -(0x1BADB002 + 0x00010000)\n"
".long 0x100000, 0x100000, 0, 0x200000, BASE + (entry32 - _start)\n"
"entry32: cli\n mov $0x1f0000, %esp\n"
" mov $0x200000, %edi\n xor %eax, %eax\n mov $0x4000, %ecx\n rep stosl\n" // 16 pages
" movl $0x201003, 0x200000\n movl $0x201003, 0x200000 + 511*8\n movl $0x204003, 0x200000 + 256*8\n"
" movl $0x202003, 0x201000\n movl $0x202003, 0x201000 + 510*8\n movl $0x203003, 0x201000 + 511*8\n"
" mov $0x202000, %edi\n mov $0x83, %eax\n mov $512, %ecx\n1: mov %eax, (%edi)\n add $0x200000, %eax\n add $8, %edi\n loop 1b\n"
" movl $0xfee0009b, 0x203000 + 503*8\n"                                    // the APIC
" movl $0x205003, 0x204000\n movl $0x206003, 0x205000\n"                    // REGION: one page table at 0x206000
" mov $(BASE + (tramp - _start)), %esi\n mov $0x8000, %edi\n mov $(tramp_end - tramp), %ecx\n rep movsb\n"
"common32: lgdt BASE + (gdtr - _start)\n"
" mov %cr4, %eax\n or $0x620, %eax\n mov %eax, %cr4\n mov $0x200000, %eax\n mov %eax, %cr3\n"
" mov $0xc0000080, %ecx\n rdmsr\n or $0x100, %eax\n wrmsr\n"
" mov %cr0, %eax\n and $~0xc, %eax\n or $0x80010003, %eax\n mov %eax, %cr0\n"
" ljmp $8, $(BASE + (entry64 - _start))\n"
".align 8\ngdt: .quad 0, 0x00af9b000000ffff, 0x00cf93000000ffff, 0x00cf9b000000ffff\n"
"gdtr: .word 31\n .long BASE + (gdt - _start)\n"
".code16\ntramp: cli\n xor %ax, %ax\n mov %ax, %ds\n lgdtl 0x8000 + (tg - tramp)\n mov %cr0, %eax\n or $1, %eax\n mov %eax, %cr0\n"
" ljmpl $0x18, $(0x8000 + (t32 - tramp))\n.align 4\ntg: .word 31\n .long BASE + (gdt - _start)\n"
".code32\nt32: mov $0x10, %ax\n mov %ax, %ds\n mov %ax, %es\n mov %ax, %ss\n mov $(BASE + (common32 - _start)), %eax\n jmp *%eax\ntramp_end:\n"
".code64\nentry64: mov $0x10, %eax\n mov %eax, %ds\n mov %eax, %es\n mov %eax, %ss\n xor %eax, %eax\n mov %eax, %fs\n mov %eax, %gs\n"
" movabs $1f, %rax\n jmp *%rax\n1: mov $1, %ecx\n lock xaddl %ecx, ncpu(%rip)\n mov %ecx, %edi\n inc %ecx\n shl $16, %rcx\n lea 0xffffffff80300000(%rcx), %rsp\n"
" movq $0, 8(%rsp)\n fninit\n call kmain\n hlt\n"
);
extern u32 ncpu; u32 ncpu = 0;
static inline void outb(u16 p, u8 v) { __asm__ volatile("outb %0,%1" :: "a"(v), "Nd"(p)); }
static inline void outl(u16 p, u32 v) { __asm__ volatile("outl %0,%1" :: "a"(v), "Nd"(p)); }
static inline void invlpg(u64 va) { __asm__ volatile("invlpg (%0)" :: "r"(va) : "memory"); }
static inline u64 rdtsc(void) { u32 a, d; __asm__ volatile("rdtsc" : "=a"(a), "=d"(d)); return (u64)d << 32 | a; }
static void puts_(const char *s) { while (*s) outb(0xe9, *s++); }
static void num(u64 v) { char b[24]; int n = 0; do b[n++] = '0' + v % 10; while (v /= 10); while (n) outb(0xe9, b[--n]); }
static volatile u32 go, stop_, ready; static u8 table[256];
static volatile u64 *const pt = (volatile u64 *)(KVA + 0x206000);
#define N 24
#define FA(i) (0x1000000ULL + (u64)(i) * 0x2000)
#define FB(i) (FA(i) + 0x1000)
// Two instructions the engine leaves to TCG, and what follows them stays on TCG too: the first store, a pause of `spin` rounds, the other stores.
static __attribute__((noinline)) void tcg_clear(volatile u64 *at, u32 n, u32 spin) {
    __asm__ volatile("xor %%eax, %%eax\n mov %3, %%rbx\n .byte 0x65, 0xd7, 0x65, 0xd7, 0x65, 0xd7\n movq $0, (%0)\n"
                     "1: dec %2\n jnz 1b\n 2: movq $0, (%0,%q1,8)\n dec %1\n jns 2b\n"
                     : "+r"(at), "+r"(n), "+r"(spin) : "r"(table) : "rax", "rbx", "memory", "cc");
}
// A read that may find the page gone: the handler steps over it.
__asm__(".text\n.code64\npeek: mov (%rdi), %rax\n ret\npf: add $8, %rsp\n addq $3, (%rsp)\n iretq\n");
extern u64 peek(volatile void *); extern u8 pf[];
static struct { u16 lo, sel, attr, mid; u32 hi, zero; } idt[32] __attribute__((aligned(16)));
static struct __attribute__((packed)) { u16 limit; void *at; } idtr = { sizeof idt - 1, idt };
static void traps(void) {
    u64 h = (u64)pf; idt[14].lo = (u16)h; idt[14].sel = 8; idt[14].attr = 0x8e00; idt[14].mid = (u16)(h >> 16); idt[14].hi = (u32)(h >> 32);
    __asm__ volatile("lidt %0" :: "m"(idtr));
}
static void delay(u64 t) { u64 s = rdtsc(); while (rdtsc() - s < t) __asm__ volatile("pause"); }
// Maps n pages, clears their entries on TCG, flushes, maps other frames there and reads.
static u64 mutate(u32 rounds, u32 n, u32 spin) {
    u64 stale = 0;
    for (u32 r = 0; r < rounds; r++) {
        for (u32 i = 0; i < n; i++) { u64 va = REGION + i * 4096ULL; pt[i] = FA(i) | 3; invlpg(va); if (*(volatile u64 *)va != FA(i)) stale++; }
        tcg_clear(pt, n - 1, spin);
        for (u32 i = 0; i < n; i++) { u64 va = REGION + i * 4096ULL; invlpg(va); pt[i] = FB(i) | 3; invlpg(va); if (*(volatile u64 *)va != FB(i)) stale++; }
        for (u32 i = 0; i < n; i++) { pt[i] = 0; invlpg(REGION + i * 4096ULL); }
    }
    return stale;
}
// ---- One mapping that moves from frame to frame. A frame holds the number of its turn, so an old mapping shows as a number that is too low.
#define SHOWN 401
#define SVA (REGION + SHOWN * 4096ULL)
#define FS_(g) (0x1800000ULL + ((g) & 63) * 0x1000)
static volatile u64 shown, seen, late; static volatile u32 moving; // moving: CPU 2 may still write the mapping
static u64 turn;
static u8 hc[4096] __attribute__((aligned(4096))); static u64 hcin[8] __attribute__((aligned(64)));
static inline void to_tcg(void) { __asm__ volatile("xor %%eax, %%eax\n .byte 0x65, 0xd7, 0x65, 0xd7, 0x65, 0xd7" :: "b"(table) : "rax"); }
static inline void wrmsr(u32 m, u64 v) { __asm__ volatile("wrmsr" :: "c"(m), "a"((u32)v), "d"((u32)(v >> 32))); }
static inline void cpuid(u32 l, u32 *a, u32 *b) { u32 c = 0, d; __asm__ volatile("cpuid" : "=a"(*a), "=b"(*b), "+c"(c), "=d"(d) : "0"(l)); }
// Hyper-V's hypercall page and the input of "flush everything on all CPUs".
static int hv(void) {
    u32 a, b; cpuid(0x40000000, &a, &b); if (a < 0x40000005 || a > 0x400000ff) return 0;
    wrmsr(0x40000000, 1ULL << 48); wrmsr(0x40000001, ((u64)hc - KVA) | 1); hcin[0] = 0; hcin[1] = 3; hcin[2] = ~0ULL; return 1;
}
static u64 flush_all(void) {
    u64 rax, c = 2, d = (u64)hcin - KVA; __asm__ volatile("call *%3" : "=a"(rax), "+c"(c), "+d"(d) : "r"(hc) : "r8", "r9", "r10", "r11", "memory"); return rax;
}
// This CPU stays on TCG and uses the mapping.
static __attribute__((noinline)) void watch(u32 rounds) {
    u64 old = 0;
    to_tcg();
    while (rounds--) { u64 e = shown; if (*(volatile u64 *)SVA < e) old++; }
    if (old) __atomic_fetch_add(&late, old, __ATOMIC_SEQ_CST);
}
// This CPU moves the mapping on TCG, several times in one stretch, and says so only through memory.
static __attribute__((noinline)) void move(u32 rounds) {
    to_tcg();
    while (rounds--) {
        u64 g = ++turn; *P2V(FS_(g)) = g; pt[SHOWN] = FS_(g) | 3; shown = g;
        for (u32 i = 0; i < 60 && seen != g; i++) {}
    }
}
// This CPU moves the mapping and flushes with a hypercall, the others use it.
static u64 flushes(u32 rounds) {
    u64 stale = 0; late = 0; turn++; *P2V(FS_(turn)) = turn; pt[SHOWN] = FS_(turn) | 3; shown = turn; flush_all(); go = 4;
    while (rounds--) {
        u64 g = ++turn; *P2V(FS_(g)) = g; pt[SHOWN] = FS_(g) | 3;
        if (flush_all() & 0xffff) { puts_("hypercall refused\n"); break; }
        shown = g; if (*(volatile u64 *)SVA < g) stale++;
        delay(3000);
    }
    go = 1; return stale + late;
}
// CPU 2 moves the mapping. This one is in the engine and flushes it with invlpg each time it hears of a move.
static u64 follow(u64 ticks) {
    u64 stale = 0, last = shown, n = 0, t = rdtsc(); go = 5;
    while (rdtsc() - t < ticks) {
        u64 g = shown; if (g == last) continue;
        invlpg(SVA); if (*(volatile u64 *)SVA < g) stale++;
        seen = last = g; n++;
    }
    go = 1; num(n); puts_(" moves followed\n"); return stale;
}
// ---- A CPU stores to a page with code on TCG and stops there with hlt. The others must still get through the code on that page.
#define CODE 0x1a00000ULL
static volatile u32 parked;
static __attribute__((noinline)) void park(void) {
    __asm__ volatile("cli\n xor %%eax, %%eax\n .byte 0x65, 0xd7, 0x65, 0xd7, 0x65, 0xd7\n movq $1, 0x800(%1)\n movl $1, (%2)\n 1: hlt\n jmp 1b" :: "b"(table), "r"(P2V(CODE)), "r"(&parked) : "rax", "memory");
}
static u64 through(u32 rounds) {
    u64 wrong = 0, n = 0;
    while (rounds--) { u64 r; __asm__ volatile("call *%2" : "=a"(r) : "D"(n), "r"(P2V(CODE)) : "memory"); if (r != ++n) wrong++; }
    return wrong;
}
// ---- The accessed bit. A CPU sets it before it uses a mapping, also one that it used before the bit was cleared and flushed. Windows moves a kernel stack that
// is in use by that rule: clear the bit, flush, copy the page, then put the new frame in with cmpxchg, which fails if anybody has used the page since.
#define MOVED 402
#define MVA (REGION + MOVED * 4096ULL)
static volatile u64 ask, told, lost, turns; static volatile u32 using_;
static int cas(volatile u64 *at, u64 old, u64 next) { return __atomic_compare_exchange_n(at, &old, next, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); }
static void clear_bit(volatile u64 *at, u64 bit, u32 how) { // the ways of a kernel to do it
    if (how == 0) { u64 v = *at; while (!cas(at, v, v & ~bit)) v = *at; }
    else if (how == 1) __asm__ volatile("lock andq %1, %0" : "+m"(*at) : "r"(~bit) : "cc");
    else if (how == 2) { u64 v = *at & ~bit; __asm__ volatile("xchgq %0, %1" : "+r"(v), "+m"(*at)); }
    else if (how == 3) __asm__ volatile("lock btrq %1, %0" : "+m"(*at) : "r"((u64)__builtin_ctzll(bit)) : "cc");
    else *at &= ~bit;
}
static u64 bits(u32 rounds) {
    volatile u64 *const at[4] = { pt + MOVED, P2V(0x205000), P2V(0x204000), P2V(0x200000 + 256 * 8) }; u64 wrong = 0;
    while (rounds--) for (u32 how = 0; how < 5; how++) {
        for (u32 l = 0; l < 4; l++) { (void)*(volatile u64 *)MVA; clear_bit(at[l], 0x20, how); invlpg(MVA); (void)*(volatile u64 *)MVA; if (!(*at[l] & 0x20)) wrong++; }
        *(volatile u64 *)MVA = 1; clear_bit(at[0], 0x40, how); invlpg(MVA); *(volatile u64 *)MVA = 2; if (!(*at[0] & 0x40)) wrong++;
    }
    return wrong;
}
// This CPU counts on the page. If it does not find what it wrote last, the page was moved under it.
static __attribute__((noinline)) void count(void) {
    u64 n = *(volatile u64 *)MVA; using_ = 1;
    while (go == 7) {
        if (!(turns & 15)) to_tcg(); // this stretch on TCG
        for (u32 i = 0; i < 50; i++) { u64 v = *(volatile u64 *)MVA; if (v != n) { lost++; n = v; } *(volatile u64 *)MVA = ++n; }
        if (told != ask) { u64 a = ask; invlpg(MVA); told = a; }
        if (!(++turns & 7)) for (u32 i = 0; i < 3000; i++) { if (told != ask) { u64 a = ask; invlpg(MVA); told = a; } __asm__ volatile("pause"); } // leaves the page alone, so some moves succeed
    }
    using_ = 0;
}
static u64 by_accessed(u32 rounds, int hyper) {
    u64 f = FA(N + 2), other = FB(N + 2), moved = 0; lost = 0; *P2V(f) = 0; pt[MOVED] = f | 0x63; invlpg(MVA); go = 7; while (!using_) __asm__ volatile("pause");
    for (u32 r = 0; r < rounds; r++) {
        if (r % 7 == 6) to_tcg();
        clear_bit(pt + MOVED, 0x20, r % 5); invlpg(MVA);
        if (hyper && (r & 3)) flush_all(); else { ask++; while (told != ask) __asm__ volatile("pause"); } // by hypercall the other CPU hears nothing of it
        volatile u64 *from = P2V(f), *to = P2V(other); for (u32 i = 0; i < 512; i++) to[i] = from[i];
        if (cas(pt + MOVED, f | 0x43, other | 0x63)) { u64 x = f; f = other; other = x; moved++; }
    }
    go = 1; while (using_) __asm__ volatile("pause");
    num(moved); puts_(" of "); num(rounds); puts_(" moves done\n"); return lost;
}
static void report(const char *what, u64 stale) { puts_(stale ? "FAIL " : "PASS "); puts_(what); puts_(": "); num(stale); puts_(" reads through an old mapping\n"); }
void kmain(u32 me) {
    traps();
    if (me) {
        __atomic_fetch_add(&ready, 1, __ATOMIC_SEQ_CST);
        while (!stop_) {
            if (go == 4) { if (me & 1) { u64 e = shown; if (*(volatile u64 *)SVA < e) __atomic_fetch_add(&late, 1, __ATOMIC_SEQ_CST); } else watch(me * 100); }
            else if (go == 6 && me == 1) park();
            else if (go == 7 && me == 1) count();
            else if (go == 7) (void)*(volatile u64 *)(MVA + 4096); // its neighbour: the engine may take in both at once
            else if (go == 5 && me == 2) { moving = 1; __atomic_thread_fence(__ATOMIC_SEQ_CST); if (go == 5) move(12); moving = 0; }
            else if (go == 2 && me == 2) tcg_clear(pt + 300, 8, 200); // stores of its own into the same table, on TCG
            else for (u32 i = 0; i < N; i++) peek((void *)(REGION + i * 4096ULL)); // the mappings are in use here too
        }
        for (;;) __asm__ volatile("cli; hlt");
    }
    for (u32 i = 0; i < N; i++) { *P2V(FA(i)) = FA(i); *P2V(FB(i)) = FB(i); }
    APIC[0xf0 / 4] = 0x1ff;
    APIC[0x300 / 4] = 0xc4500; delay(30000000); APIC[0x300 / 4] = 0xc4608; delay(1000000); APIC[0x300 / 4] = 0xc4608;
    u64 t = rdtsc(); while (ready < 3 && rdtsc() - t < 6000000000ULL) __asm__ volatile("pause");
    num(ready + 1); puts_(" CPUs\n");
    go = 1; report("one table, several stores in one stretch of TCG", mutate(3000, N, 400));
    go = 1; report("the same without a pause", mutate(6000, N, 1));
    go = 1; report("one store", mutate(60000, 1, 1));
    go = 2; report("another CPU on TCG writes the same table", mutate(3000, N, 1));
    go = 2; report("another CPU on TCG, one store", mutate(20000, 1, 1));
    turn = 64; *P2V(FS_(turn)) = turn; pt[SHOWN] = FS_(turn) | 3; shown = turn; invlpg(SVA);
    report("another CPU on TCG moves a page, invlpg here", follow(8000000000ULL)); __atomic_thread_fence(__ATOMIC_SEQ_CST); while (moving) __asm__ volatile("pause"); // its last move counts too, or it would come into the next test
    int hyper = hv(); if (hyper) report("flush hypercall with other CPUs on TCG", flushes(20000)); else puts_("no Hyper-V hypercalls\n");
    pt[MOVED] = FA(N + 1) | 0x63; pt[MOVED + 1] = FB(N + 1) | 0x63;
    { u64 w = bits(2000); puts_(w ? "FAIL " : "PASS "); puts_("accessed and dirty bits come back after a flush: "); num(w); puts_(" missing\n"); }
    { u64 w = by_accessed(60000, hyper); puts_(w ? "FAIL " : "PASS "); puts_("a page in use moves by its accessed bit: "); num(w); puts_(" times a write was lost\n"); }
    { static const u8 add[] = { 0x48, 0x8d, 0x47, 0x01, 0xeb, 0x00, 0x90, 0xc3 }; for (u32 i = 0; i < sizeof add; i++) ((volatile u8 *)P2V(CODE))[i] = add[i]; } // lea 1(%rdi), %rax; jmp; nop; ret
    report("code on a page that a halted CPU wrote on TCG, before", through(1000));
    go = 6; while (!parked) __asm__ volatile("pause");
    delay(3000000); report("code on a page that a halted CPU wrote on TCG", through(3000));
    stop_ = 1; puts_("done\n"); outl(0xf4, 0);
    for (;;) __asm__ volatile("cli; hlt");
}
