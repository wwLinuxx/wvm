// The third kernel of tools/test-page-tables.sh: page tables that change places under one address space while other CPUs read through them.
//
// Windows takes a whole page table away when memory is short and puts another one in its place. The engine used to keep its copy of the old one then, if the
// table above it had just come under its watch again: the program went on through mappings that no longer were, and wrote into other programs' memory.
// Every frame says what it holds. An entry leaves a table only with a flush on every CPU after it, and only then its frame is used anew.
#define TABLES
#pragma clang diagnostic ignored "-Wunused-function"
#include "spaces.c"
#define NREG 6                                // regions of 2 MB, each with a page table of its own
#define NPG 16
#define RV(r, p) (PVA + ((u64)(r) << 21) + (u64)(p) * 4096)
#define TTAG(r, p, q) (0x7A00000000000000ULL | (u64)(r) << 40 | (u64)(p) << 32 | ((q) & 0xffffffff))
static struct __attribute__((aligned(128))) { volatile u32 lk; volatile u64 seq; u64 table, run, large, fr[NPG]; } rg[NREG];
static volatile u32 hush, tmoved, pmoved, larges, phase;
static inline volatile u64 *pdep(u64 va) { return ptep((u64)ptep(va)); }
// Queues, not stacks: a frame given back waits until all others have been used, as on Windows' lists of free pages. Its next use would hide what is wrong.
// Single frames, runs of 64 KB, which the engine maps in one piece, and pages of 2 MB.
static struct queue { volatile u32 lk; u32 head, tail, n, *at; } frames = { .n = POOLN, .at = pool }, runs, chunks; static u32 run_at[1024], chunk_at[48];
static u64 take(struct queue *q) { lock(&q->lk); u64 f = (u64)q->at[q->head++ % q->n] << 12; unlock(&q->lk); return f; }
static void give(struct queue *q, u64 f) { if (!f) return; lock(&q->lk); q->at[q->tail++ % q->n] = (u32)(f >> 12); unlock(&q->lk); }
// The first 16 bytes are code that returns the tag.
static void page(u64 f, u64 tag) { volatile u64 *p = P2V(f); p[0] = 0xb848 | tag << 16; p[1] = tag >> 48 | 0x9090909090c30000ULL; for (int j = 2; j < 512; j++) p[j] = tag; }
static void flush(u32 me, u32 r) { if (hvok && (rnd(me) & 3)) flush_all(); else { shoot(me, (u64)ptep(RV(r, 0))); for (u32 p = 0; p < NPG; p++) shoot(me, RV(r, p)); } }
// New frames for the pages of a region, once no CPU can reach the old ones any more.
static void renew(u32 me, u32 r, u64 q, u64 run, u64 large) {
    if (!rg[r].run && !rg[r].large) for (u32 p = 0; p < NPG; p++) give(&frames, rg[r].fr[p]);
    give(&runs, rg[r].run); give(&chunks, rg[r].large); rg[r].run = run; rg[r].large = large;
    for (u32 p = 0; p < NPG; p++) { rg[r].fr[p] = run ? run + p * 4096 : large ? large + p * 4096 : take(&frames); page(rg[r].fr[p], TTAG(r, p, q)); }
}
// As Windows does for a page table: entry away, flush, a new table with new pages behind it. Or one large page.
static void new_table(u32 me, u32 r) {
    u64 q = rg[r].seq, old = rg[r].table; rg[r].seq = q + 1; __asm__ volatile("" ::: "memory");
    volatile u64 *pde = pdep(RV(r, 0));
    if (rnd(me) & 3) { // so many stores to one table that the engine stops watching it, which it takes up again at the next access
        __atomic_fetch_add(&hush, 1, __ATOMIC_SEQ_CST); delay(3000); volatile u64 *idle = pdep(RV(500, 0)); for (int i = 0; i < 80; i++) *idle = 0; __atomic_fetch_sub(&hush, 1, __ATOMIC_SEQ_CST); delay(rnd(me) % 6000);
    }
    *pde = 0; flush(me, r);
    if (phase && !(rnd(me) & 3)) { renew(me, r, q + 2, 0, take(&chunks)); rg[r].table = 0; *pde = rg[r].large | 0xe3; __atomic_fetch_add(&larges, 1, __ATOMIC_SEQ_CST); }
    else {
        u64 t = take(&frames); volatile u64 *l1 = P2V(t); for (int i = 0; i < 512; i++) l1[i] = 0;
        renew(me, r, q + 2, rnd(me) & 1 ? take(&runs) : 0, 0); for (u32 p = 0; p < NPG; p++) l1[p] = rg[r].fr[p] | 0x63;
        *pde = t | 0x63; rg[r].table = t; __atomic_fetch_add(&tmoved, 1, __ATOMIC_SEQ_CST);
    }
    give(&frames, old); __asm__ volatile("" ::: "memory"); rg[r].seq = q + 2;
}
// The pages alone, as when a program gives memory back and takes some again. The tag of the whole region changes with them.
static void new_pages(u32 me, u32 r) {
    u64 q = rg[r].seq; rg[r].seq = q + 1; __asm__ volatile("" ::: "memory");
    for (u32 p = 0; p < NPG; p++) *ptep(RV(r, p)) = 0;
    flush(me, r); renew(me, r, q + 2, rnd(me) & 1 ? take(&runs) : 0, 0);
    for (u32 p = 0; p < NPG; p++) *ptep(RV(r, p)) = rg[r].fr[p] | 0x63;
    __asm__ volatile("" ::: "memory"); rg[r].seq = q + 2; __atomic_fetch_add(&pmoved, 1, __ATOMIC_SEQ_CST);
}
// With CR0.TS set a CPU goes through a copy of the tables of its own, as ring 0 and ring 3 of one program do.
static void other_mode(void) { u64 r; __asm__ volatile("mov %%cr0, %0\n xor $8, %0\n mov %0, %%cr0" : "=r"(r)); }
static void tables(u32 me, u64 ticks) {
    u64 t = rdtsc(); u32 n = 0; cpu_[me].x = 2463534242u ^ (me * 0x9e3779b9u) ^ (u32)t; if (!cpu_[me].x) cpu_[me].x = 1;
    setcr3(sp[0].cr3);
    while (!stopall) {
        poll(me); if (!(++n & 255) && !me) { u64 now = rdtsc() - t; phase = (u32)(now * 3 / ticks); if (now > ticks) stopall = 1; }
        u32 a = rnd(me), r = a % NREG;
        if (phase > 0 && !(a & 0xfe00000)) other_mode();
        if (phase > 1 && !(rnd(me) & 0x3ff)) to_tcg(); // only at the end: a CPU coming back from there drops so much that it hides the rest
        if (!(a & (me ? 0x1f0000 : 0x30000)) && (!me || phase)) {
            if (!trylock(&rg[r].lk)) continue;
            if ((rnd(me) & 1) || rg[r].large) new_table(me, r); else new_pages(me, r);
            unlock(&rg[r].lk);
        } else if (!hush) {
            u32 p = (a >> 8) % NPG; u64 s1 = rg[r].seq; __asm__ volatile("" ::: "memory");
            volatile u64 *at = (volatile u64 *)(RV(r, p) + (((a >> 12) & 0xff8) | 16)); u64 v = peek(at); __asm__ volatile("" ::: "memory");
            if (!(s1 & 1) && rg[r].seq == s1 && v != TTAG(r, p, s1) && v != ~TTAG(r, p, s1)) complain(me, "region", (u64)at, TTAG(r, p, s1), v);
            cpu_[me].reads++;
            if (phase && !(a & 0xf000000)) {
                s1 = rg[r].seq; __asm__ volatile("" ::: "memory"); v = ((u64 (*)(void))RV(r, p))(); __asm__ volatile("" ::: "memory");
                if (!(s1 & 1) && rg[r].seq == s1 && v != TTAG(r, p, s1)) complain(me, "code", RV(r, p), TTAG(r, p, s1), v);
                cpu_[me].ureads++;
            }
        }
        if (phase && !(a & 0xff00000) && trylock(&rg[r].lk)) { // what is written has to arrive in the frame that the table names
            u32 p = (a >> 8) % NPG, j = ((a >> 12) & 511) | 2; u64 v = TTAG(r, p, rg[r].seq); *(volatile u64 *)(RV(r, p) + j * 8) = ~v; u64 there = P2V(rg[r].fr[p])[j];
            if (there != ~v) complain(me, "written elsewhere", RV(r, p) + j * 8, ~v, there);
            *(volatile u64 *)(RV(r, p) + j * 8) = v; unlock(&rg[r].lk);
        }
    }
    setcr3(0x200000);
}
void kmain(u32 me) {
    traps();
    if (me) { __atomic_fetch_add(&ready, 1, __ATOMIC_SEQ_CST); while (go != 9) __asm__ volatile("pause"); tables(me, 0); __atomic_fetch_add(&ready, 100, __ATOMIC_SEQ_CST); for (;;) { poll(me); __asm__ volatile("pause"); } }
    u32 n = start_cpus(); frames.tail = poolh;
    runs.at = run_at; chunks.at = chunk_at; runs.n = 1024; chunks.n = 48; runs.tail = chunks.tail = 0;
    for (u32 i = 0; i < 1024; i++) give(&runs, 0x12000000ULL + i * 0x10000ULL); for (u32 i = 0; i < 48; i++) give(&chunks, 0x18000000ULL + i * 0x200000ULL);
    u64 f[3]; for (int i = 0; i < 3; i++) { f[i] = take(&frames); for (int j = 0; j < 512; j++) P2V(f[i])[j] = 0; }
    volatile u64 *l4 = P2V(f[0]), *k = P2V(0x200000); l4[0] = k[0]; l4[256] = k[256]; l4[511] = k[511]; l4[SELF] = f[0] | 3; l4[1] = f[1] | 3; P2V(f[1])[0] = f[2] | 3; sp[0].cr3 = f[0];
    for (u32 r = 0; r < NREG; r++) {
        u64 t = take(&frames); rg[r].table = t; rg[r].seq = 2; for (int j = 0; j < 512; j++) P2V(t)[j] = 0;
        for (u32 p = 0; p < NPG; p++) { rg[r].fr[p] = take(&frames); page(rg[r].fr[p], TTAG(r, p, 2)); P2V(t)[p] = rg[r].fr[p] | 0x63; }
        P2V(f[2])[r] = t | 0x63;
    }
    puts_("start\n"); go = 9; tables(0, SECS * 1000000000ULL);
    while (ready / 100 < n) { poll(0); __asm__ volatile("pause"); }
    u64 bad = 0, reads = 0, calls = 0; for (u32 i = 0; i <= n; i++) { bad += cpu_[i].bads; calls += cpu_[i].ureads; reads += cpu_[i].reads; }
    puts_("tables "); num(tmoved); puts_(" large "); num(larges); puts_(" pages "); num(pmoved); puts_(" reads "); num(reads); puts_(" calls "); num(calls); puts_(" wrong "); num(bad); puts_("\n");
    puts_(bad ? "FAIL\n" : "PASS\n"); puts_("done\n"); outl(0xf4, 0); for (;;) __asm__ volatile("cli; hlt");
}
