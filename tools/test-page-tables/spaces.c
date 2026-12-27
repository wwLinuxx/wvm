// The second kernel of tools/test-page-tables.sh, for all CPUs at once: what Windows does to page tables, in small.
//
// Shared kernel pages move to other frames, by invlpg on every CPU or by Hyper-V's flush hypercall. Address spaces come and go, and their page tables become
// data and other tables. Some instructions run on QEMU's TCG. Every frame says what it holds, so a read through an old mapping shows, and a CPU that waits for
// another one for ever shows as a kernel that does not finish: with three CPUs the engine once stopped here within a second.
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
static volatile u32 go, ready; static u8 table[256];
// A read that may find the page gone: the handler steps over it. From a call into a page that is gone it returns to the caller, with 0.
__asm__(".text\n.code64\npeek: mov (%rdi), %rax\n ret\npf: cmpq $peek, 8(%rsp)\n jne 2f\n add $8, %rsp\n addq $3, (%rsp)\n iretq\n"
"2: cmpl $0x80, 12(%rsp)\n jne 1f\n add $8, %rsp\n mov 24(%rsp), %rcx\n mov (%rcx), %rdx\n mov %rdx, (%rsp)\n addq $8, 24(%rsp)\n xor %eax, %eax\n iretq\n1: mov (%rsp), %rdi\n mov 8(%rsp), %rsi\n mov %cr2, %rdx\n mov 32(%rsp), %rcx\n and $~15, %rsp\n call badpf\n");
extern u64 peek(volatile void *); extern u8 pf[];
static struct { u16 lo, sel, attr, mid; u32 hi, zero; } idt[32] __attribute__((aligned(16)));
static struct __attribute__((packed)) { u16 limit; void *at; } idtr = { sizeof idt - 1, idt };
static void traps(void) {
    u64 h = (u64)pf; idt[14].lo = (u16)h; idt[14].sel = 8; idt[14].attr = 0x8e00; idt[14].mid = (u16)(h >> 16); idt[14].hi = (u32)(h >> 32);
    __asm__ volatile("lidt %0" :: "m"(idtr));
}
static void delay(u64 t) { u64 s = rdtsc(); while (rdtsc() - s < t) __asm__ volatile("pause"); }
// ---- Hyper-V, and an instruction that the engine leaves to TCG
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


// ---- Windows in small: shared kernel pages that move, address spaces that come and go, frames that go from table to data and back.
#define CAN(k) (0xffff000000000000ULL + ((u64)(k) << 39))
#ifndef NSP
#define NSP 700
#endif
#ifndef NSLOT
#define NSLOT 1024
#endif
#define PRIVN 12
#ifndef NOHV
#define NOHV 0
#endif
#ifndef P_READ
#define P_READ 400
#define P_MOVE 520
#define P_CR3 720
#define P_PRIV 950
#define P_MAKE 990
#endif
#ifndef P_TCG
#define P_TCG 0xffffffff
#endif
#define PVA 0x0000008000000000ULL            // slot 1: private, user
#define SELF 302
#define SELFVA CAN(SELF)
#define SV(i) (REGION + (u64)(i) * 4096ULL)
static inline volatile u64 *ptep(u64 va) { return (volatile u64 *)(SELFVA + ((va & 0xffffffffffffULL) >> 9 & ~7ULL)); }
static inline void setcr3(u64 v) { __asm__ volatile("mov %0, %%cr3" :: "r"(v) : "memory"); }
#define POOL0 0x2000000ULL
#define POOLN 0x19000
static u32 pool[POOLN]; static volatile u32 poolh, poollk;
static inline void lock(volatile u32 *l) { while (__atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE)) while (*l) __asm__ volatile("pause"); }
static inline int trylock(volatile u32 *l) { return !__atomic_exchange_n(l, 1, __ATOMIC_ACQUIRE); }
static inline void unlock(volatile u32 *l) { __atomic_store_n(l, 0, __ATOMIC_RELEASE); }
#ifndef POOLUSE
#define POOLUSE 20000
#endif
// A stack, so that a frame just given back is the next one used.
static u64 fget(void) { lock(&poollk); if (!poolh) { puts_("POOL EMPTY\n"); for (;;) __asm__("hlt"); } u64 f = pool[--poolh]; unlock(&poollk); return f << 12; }
static void fput(u64 f) { lock(&poollk); pool[poolh++] = (u32)(f >> 12); unlock(&poollk); }
static struct { volatile u32 lk, refs, live, gen; u64 cr3, fr[4 + PRIVN]; } sp[NSP];
static struct { volatile u32 lk; volatile u32 pad; volatile u64 seq; u64 frame; } sl[NSLOT];
#define STAG(i, q) (0x5100000000000000ULL | (u64)(i) << 32 | ((q) & 0xffffffff))
#define PTAG(s, g, p) (0xA200000000000000ULL | (u64)(s) << 40 | (u64)(p) << 32 | (g))
static struct __attribute__((aligned(128))) { volatile u64 ack, sw, remap, reads, preads, ureads, mk, bads; u32 x; } cpu_[8];
static volatile u64 fl_tail; static volatile u64 fl_ring[4096]; static volatile u32 fl_lk; static volatile u32 ncpus_, stopall, outlk; static volatile u32 hvok;
static u32 rnd(u32 me) { u32 x = cpu_[me].x; x ^= x << 13; x ^= x >> 17; x ^= x << 5; return cpu_[me].x = x; }
static void hexn(u64 v);
__attribute__((used)) void badpf(u64 err, u64 rip, u64 cr2, u64 rsp) { u64 cr3; __asm__ volatile("mov %%cr3, %0" : "=r"(cr3)); lock(&outlk); puts_("PAGE FAULT err "); hexn(err); puts_("rip "); hexn(rip); puts_("cr2 "); hexn(cr2); puts_("rsp "); hexn(rsp); puts_("cr3 "); hexn(cr3); puts_("pte "); if (cr2 >> 47 || (cr2 < 0x8000010000ULL && cr2 >= 0x8000000000ULL)) hexn((u64)peek((void *)ptep(cr2))); puts_("\n"); unlock(&outlk); for (;;) __asm__ volatile("cli; hlt"); }
static void hexn(u64 v) { for (int i = 60; i >= 0; i -= 4) outb(0xe9, "0123456789abcdef"[v >> i & 15]); outb(0xe9, ' '); }
static void poll(u32 me) { u64 t = fl_tail, a = cpu_[me].ack; if (a == t) return; for (; a < t; a++) invlpg(fl_ring[a & 4095]); cpu_[me].ack = t; }
static void shoot(u32 me, u64 va) {
    if (hvok && (rnd(me) & 3)) { invlpg(va); flush_all(); return; }
    while (!trylock(&fl_lk)) poll(me);
    u64 t = fl_tail; fl_ring[t & 4095] = va; fl_tail = t + 1; unlock(&fl_lk);
    for (u32 i = 0; i < ncpus_; i++) while (cpu_[i].ack < t + 1) { poll(me); __asm__ volatile("pause"); }
}
static void complain(u32 me, const char *what, u64 va, u64 want, u64 got) {
    if (cpu_[me].bads++ > 6) return;
    u64 a = (u64)peek((void *)va), pte = (u64)peek(ptep(va)); invlpg(va); u64 b = (u64)peek((void *)va); u64 cr3; __asm__ volatile("mov %%cr3, %0" : "=r"(cr3)); setcr3(cr3); u64 d = (u64)peek((void *)va);
    lock(&outlk); puts_("WRONG "); puts_(what); puts_(" cpu "); num(me); puts_(" va "); hexn(va); puts_("want "); hexn(want); puts_("got "); hexn(got); puts_("again "); hexn(a); puts_("pte "); hexn(pte); puts_("invlpg "); hexn(b); puts_("cr3 "); hexn(d); puts_("\n"); unlock(&outlk);
}
static void fill(u64 f, u64 tag, u32 me) { volatile u64 *p = P2V(f); for (int j = 0; j < 512; j += 2) { p[j] = tag; p[j + 1] = SV(rnd(me) % NSLOT) + (rnd(me) & 0xff0); } }
// ring 3: read one word and come back
__asm__(".text\n.code64\nuser_read: movabs $0x8000000000, %rcx\n mov $2, %r11d\n sysretq\nlstar: ret\nucode: mov (%rdi), %rax\n add 8(%rdi), %rdx\n syscall\n");
extern u64 user_read(volatile void *); extern u8 lstar[], ucode[]; static u64 uframe;
static void make(u32 me, u32 s) {
    u64 *f = sp[s].fr; for (int i = 0; i < 4 + PRIVN; i++) f[i] = fget();
    volatile u64 *l4 = P2V(f[0]), *l3 = P2V(f[1]), *l2 = P2V(f[2]), *l1 = P2V(f[3]), *k = P2V(0x200000);
    for (int i = 0; i < 512; i++) l4[i] = 0; for (int i = 0; i < 512; i++) l3[i] = 0; for (int i = 0; i < 512; i++) l2[i] = 0; for (int i = 0; i < 512; i++) l1[i] = 0;
    l4[0] = k[0]; l4[256] = k[256]; l4[511] = k[511]; l4[SELF] = f[0] | 3; l4[1] = f[1] | 7; l3[0] = f[2] | 7; l2[0] = f[3] | 7; l1[0] = uframe | 5;
    u32 g = ++sp[s].gen;
    for (int i = 0; i < PRIVN; i++) { fill(f[4 + i], PTAG(s, g, i), me); l1[1 + i] = f[4 + i] | 7; }
    sp[s].cr3 = f[0]; __atomic_store_n(&sp[s].live, 1, __ATOMIC_RELEASE); cpu_[me].mk++;
}
static void work(u32 me, u64 ticks) {
    u64 t = rdtsc(); u32 cur = ~0u, n = 0;
    cpu_[me].x = 2463534242u ^ (me * 0x9e3779b9u) ^ (u32)t; if (!cpu_[me].x) cpu_[me].x = 1;
    while (!stopall) {
        poll(me);
        if (!(++n & 1023) && !me && rdtsc() - t > ticks) stopall = 1;
        u32 r = rnd(me), op = r % 1000, a = rnd(me);
        if (op < P_READ) { // read shared kernel pages
            u32 i = a % NSLOT;
            for (u32 q = 0; q < 4; q++) {
                u64 s1 = sl[i].seq; __asm__ volatile("" ::: "memory");
                volatile u64 *p = (volatile u64 *)(SV(i) + ((a >> 8) & 0xff0)); u64 v = peek(p), nx = peek(p + 1); __asm__ volatile("" ::: "memory");
                if (!(s1 & 1) && sl[i].seq == s1) { if (v != STAG(i, s1)) complain(me, "shared", (u64)p, STAG(i, s1), v); i = (u32)((nx - REGION) >> 12) % NSLOT; } else i = (i + 1) % NSLOT;
                cpu_[me].reads++;
            }
        } else if (op < P_MOVE) { // move a shared kernel page
            u32 i = a % NSLOT; if (!trylock(&sl[i].lk)) continue;
            u64 va = SV(i), q = sl[i].seq, old = sl[i].frame; sl[i].seq = q + 1; __asm__ volatile("" ::: "memory");
            volatile u64 *pte = (r & 0x10000) && cur != ~0u ? ptep(va) : P2V((*P2V(0x205000 + (i >> 9) * 8) & ~0xfffULL) + (i & 511) * 8);
            *pte = 0; shoot(me, va);
            u64 f = fget(); fput(old);
            if (r & 0x20000) { fill(f, STAG(i, q + 2), me); *pte = f | 0x63; }
            else { *pte = f | 0x63; volatile u64 *p = (volatile u64 *)va; for (int j = 0; j < 512; j += 2) { p[j] = STAG(i, q + 2); p[j + 1] = SV(rnd(me) % NSLOT) + (j * 8 & 0xff0); }
                   volatile u64 *al = P2V(f); for (int j = 0; j < 512; j += 2) if (al[j] != STAG(i, q + 2)) { complain(me, "written elsewhere", va + j * 8, STAG(i, q + 2), al[j]); break; } }
            if (r & 0x40000) invlpg(va);
            sl[i].frame = f; __asm__ volatile("" ::: "memory"); sl[i].seq = q + 2; unlock(&sl[i].lk); cpu_[me].remap++;
        } else if (op < P_CR3) { // another address space
            u32 s = (r & 0x700000) ? (a % 40) * 17 % NSP : a % NSP; if (!sp[s].live) continue;
            __atomic_fetch_add(&sp[s].refs, 1, __ATOMIC_SEQ_CST); if (!sp[s].live) { __atomic_fetch_sub(&sp[s].refs, 1, __ATOMIC_SEQ_CST); continue; }
            setcr3(sp[s].cr3); if (cur != ~0u) __atomic_fetch_sub(&sp[cur].refs, 1, __ATOMIC_SEQ_CST); cur = s; cpu_[me].sw++;
        } else if (op < P_PRIV) { // private pages, half of the time from ring 3
            if (cur == ~0u) continue; u32 pg = a % PRIVN; volatile u64 *p = (volatile u64 *)(PVA + 4096 + pg * 4096 + ((a >> 8) & 0xff0)); u64 want = PTAG(cur, sp[cur].gen, pg);
            if (r & 0x10000) { u64 v = user_read(p); cpu_[me].ureads++; if (v != want) complain(me, "private from ring 3", (u64)p, want, v); }
            else { u64 v = *p; cpu_[me].preads++; if (v != want) complain(me, "private", (u64)p, want, v); }
        } else if (op < P_MAKE) { // end one address space and start another
            u32 s = a % NSP; if (s == cur || !trylock(&sp[s].lk)) continue;
            if (sp[s].live) { __atomic_store_n(&sp[s].live, 0, __ATOMIC_SEQ_CST); if (__atomic_load_n(&sp[s].refs, __ATOMIC_SEQ_CST)) { sp[s].live = 1; unlock(&sp[s].lk); continue; }
                volatile u64 *l1 = P2V(sp[s].fr[3]); if (r & 0x10000) for (int i = 0; i <= PRIVN; i++) l1[i] = 0;
                for (int i = 0; i < 4 + PRIVN; i++) fput(sp[s].fr[(i * 5 + 3) % (4 + PRIVN)]); }
            make(me, s); unlock(&sp[s].lk);
        } else if (r & P_TCG) to_tcg();
    }
    setcr3(0x200000);
}
// Wakes the other CPUs and fills the pool. Returns how many others there are.
static u32 start_cpus(void) {
    APIC[0xf0 / 4] = 0x1ff;
    APIC[0x300 / 4] = 0xc4500; delay(30000000); APIC[0x300 / 4] = 0xc4608; delay(1000000); APIC[0x300 / 4] = 0xc4608;
    delay(1500000000ULL); u32 n = ready; ncpus_ = n + 1; num(n + 1); puts_(" CPUs\n"); hvok = hv() && !NOHV; num(hvok); puts_(" hv\n"); cpu_[0].x = 77;
    for (u32 i = 0; i < POOLUSE; i++) pool[poolh++] = (u32)((POOL0 >> 12) + i);
    return n;
}
#ifndef TABLES
void kmain(u32 me) {
    traps();
    { u32 a, d; __asm__ volatile("rdmsr" : "=a"(a), "=d"(d) : "c"(0xc0000080)); wrmsr(0xc0000080, (u64)d << 32 | a | 1); wrmsr(0xc0000081, (8ULL << 32) | (0x18ULL << 48)); wrmsr(0xc0000082, (u64)lstar); wrmsr(0xc0000084, 0x700); }
    if (me) { __atomic_fetch_add(&ready, 1, __ATOMIC_SEQ_CST); while (go != 9) __asm__ volatile("pause"); work(me, 0); __atomic_fetch_add(&ready, 100, __ATOMIC_SEQ_CST); for (;;) { poll(me); __asm__ volatile("pause"); } }
    u32 n = start_cpus();
    uframe = fget(); for (int i = 0; i < 32; i++) ((volatile u8 *)P2V(uframe))[i] = ucode[i];
    for (u32 i = 0; i < NSLOT; i += 512) { u64 f = i ? fget() : 0x206000; for (int j = 0; j < 512; j++) P2V(f)[j] = 0; P2V(0x205000)[i >> 9] = f | 3; }
    setcr3(0x200000);
    for (u32 i = 0; i < NSLOT; i++) { u64 f = fget(); fill(f, STAG(i, 2), 0); sl[i].seq = 2; sl[i].frame = f; P2V((P2V(0x205000)[i >> 9]) & ~0xfffULL)[i & 511] = f | 0x63; }
    for (u32 i = 0; i < NSP; i++) make(0, i);
    puts_("start\n"); go = 9; work(0, SECS * 1000000000ULL);
    while (ready / 100 < n) { poll(0); __asm__ volatile("pause"); }
    u64 all = 0;
    for (u32 i = 0; i <= n; i++) { num(i); puts_(": cr3 "); num(cpu_[i].sw); puts_(" moved "); num(cpu_[i].remap); puts_(" reads "); num(cpu_[i].reads); puts_(" private "); num(cpu_[i].preads); puts_(" ring3 "); num(cpu_[i].ureads); puts_(" spaces "); num(cpu_[i].mk); puts_(" wrong "); num(cpu_[i].bads); puts_("\n"); all += cpu_[i].bads; }
    puts_(all ? "FAIL\n" : "PASS\n"); puts_("done\n"); outl(0xf4, 0); for (;;) __asm__ volatile("cli; hlt");
}
#endif
