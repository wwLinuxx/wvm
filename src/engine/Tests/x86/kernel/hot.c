// Hot loops while another CPU takes their pages away, as an operating system does when it trims, copies on write or compacts memory. Built on the kernel of smp.c.
// A hot loop in ring 3 is translated a second time, with variables, upper halves of vectors and results kept in ARM registers. All of it must be right again at every
// page fault and interrupt. Each loop (hotstubs.s) runs in ring 0 first, where that translation is never used. That result, all registers and pages, is the reference.
// One process runs one loop, by number from port 0xF7, so that the engine's statistics tell whether the loop used what it is meant to test: Tests/test-hot-loops.py.
#define HOT_LOOPS
#include "smp.c"

#define HOT_VA 0x20000000ULL        // two pages in a row
#define FAR_VA (HOT_VA + 0x10000ULL) // the third
#define CODE_PAGES 2
#define MOVABLE (3 + CODE_PAGES)
#define ROUNDS 12

struct Run {
    u8 ymm[16][32];
    u64 gpr[15]; // as in Frame: r15..r8, rdi, rsi, rbp, rdx, rcx, rbx, rax
    u64 rip, cs, rflags, rsp, ss;
};
typedef struct {
    struct Run run;
    u64 page[3][512];
} Result;

// Name, 32-bit, rounds. The last one is for test_other_writer.
#define LOOPS(X)                                                                                                                                                     \
    X(stack64, 0, 3000000) X(stack32, 1, 3000000) X(array64, 0, 12000) X(array32, 1, 12000) X(twoarrays, 0, 12000) X(copyymm, 0, 20000) X(ymm4, 0, 3000000)          \
    X(ymm8, 0, 1500000) X(x87, 0, 2000000) X(x87_32, 1, 2000000) X(invariant64, 0, 3000000) X(invariant32, 1, 3000000) X(constant, 0, 3000000)                       \
    X(call64, 0, 2000000) X(call32, 1, 2000000) X(callptr, 0, 2000000) X(calllocal, 0, 2000000) X(twopages, 0, 2000000) X(carry, 0, 3000000)                         \
    X(othersslot, 0, 30000000)
#define DECLARE(n, bits32, count) extern char loop_##n[], loop_##n##_end[];
LOOPS(DECLARE)
#define ENTRY(n, bits32, count) {#n, loop_##n, loop_##n##_end, bits32, count},
static const struct {
    const char *name;
    char *code, *end;
    u32 bits32;
    u64 count;
} loops[] = {LOOPS(ENTRY)};
enum { N_LOOPS = sizeof loops / sizeof loops[0], OTHERS_SLOT = N_LOOPS - 1 };

extern void enter_run(struct Run *, u64 *saved_rsp);
extern void save_ymm(struct Run *);

static const u64 page_va[MOVABLE] = {HOT_VA, HOT_VA + 4096, FAR_VA, USER_VA, USER_VA + 4096};
static u64 *page_pte[MOVABLE], page_frame[MOVABLE][2];
static u32 page_at[MOVABLE];
static bool poisoned[MOVABLE];
static struct Run result_run[MAX_CPUS] __attribute__((aligned(64)));
static Result reference, now;
static volatile u32 hot_phase, hot_stop, moving;
static u64 snapshot[512], moves, late_stores, lost_dirty;

static bool hot_fault(Frame *f, u32 me) {
    u64 va;
    __asm__ volatile("mov %%cr2, %0" : "=r"(va));
    for (int i = 0; i < MOVABLE; i++) {
        if (page_va[i] != (va & ~4095ULL))
            continue;
        percpu[me].pf_count++;
        u64 need = P | (f->err & 2 ? W : 0);
        sti(); // the mover waits for this CPU's answer
        while ((__atomic_load_n(page_pte[i], __ATOMIC_ACQUIRE) & need) != need)
            pause();
        cli();
        return true;
    }
    say("page fault at address ", va, "");
    say("  error ", f->err, "");
    return false;
}
static void hot_leave(Frame *f, u32 me) {
    struct Run *r = &result_run[me];
    for (int i = 0; i < 15; i++)
        r->gpr[i] = ((u64 *)f)[i];
    r->rip = f->rip;
    r->rflags = f->rflags;
    r->rsp = f->rsp;
}

static void shoot(u64 va) {
    shoot_va = va;
    invlpg(va);
    u32 want = acks + ncpus - 1;
    send_ipi_others(V_IPI);
    while (acks != want)
        pause();
}

// One page goes to its other frame. The old frame gets a pattern: who still writes into it, or reads from it, uses memory that belongs to somebody else by now.
#define POISON 0xCCCCCCCCCCCCCCCCULL
static void move_page(int i, u64 how) {
    u64 *pte = page_pte[i], flags = P | U | (i < 3 ? W | NX : 0), va = page_va[i];
    u64 from = page_frame[i][page_at[i]], to = page_frame[i][page_at[i] ^ 1];
    for (int k = 0; poisoned[i] && k < 512; k++)
        late_stores += phys(to)[k] != POISON;
    poisoned[i] = true;
    // From here a store must set the dirty bit again.
    __atomic_fetch_and(pte, ~0x60ULL, __ATOMIC_ACQ_REL);
    shoot(va);
    memcpy(snapshot, phys(from), 4096);
    spin(how & 1 ? 2000 : 60000);
    u64 was;
    if (how & 2) { // copy on write: first read only, then the copy
        was = __atomic_exchange_n(pte, from | (flags & ~W), __ATOMIC_ACQ_REL);
        shoot(va);
    } else { // gone for a while
        was = __atomic_exchange_n(pte, 0, __ATOMIC_ACQ_REL);
        shoot(va);
    }
    u64 *a = phys(from), *b = phys(to);
    int changed = -1;
    for (int k = 0; k < 512; k++) {
        b[k] = a[k];
        if (changed < 0 && b[k] != snapshot[k])
            changed = k;
    }
    if (changed >= 0 && !(was & 0x40) && !lost_dirty++) {
        lock(&print_lock);
        puts_("  first store without it: page "), putu(i), puts_(", slot "), putu(changed), puts_(" was "), putu(snapshot[changed]), puts_(", is "), putu(b[changed]);
        puts_(", kind of move "), putu(how & 3), puts_(", entry "), putu(was & 0xFFF), puts_("\n");
        unlock(&print_lock);
    }
    __atomic_store_n(pte, to | flags, __ATOMIC_RELEASE);
    shoot(va);
    for (int k = 0; k < 512; k++)
        a[k] = POISON;
    page_at[i] ^= 1;
    moves++;
}

static u64 pattern(u64 i) { return (i + 1) * 0x0101010101010101ULL; }
static void run_loop(u32 me, int n, u32 ring, Result *out) {
    for (int i = 0; i < 3; i++)
        for (u64 k = 0; k < 512; k++)
            ((volatile u64 *)page_va[i])[k] = (u64)i << 32 | k;
    struct Run r;
    for (int i = 0; i < 16; i++)
        for (int k = 0; k < 4; k++)
            ((u64 *)r.ymm[i])[k] = pattern(16 + 4 * i + k);
    for (int i = 0; i < 15; i++)
        r.gpr[i] = pattern(i);
    r.gpr[8] = HOT_VA;
    r.gpr[9] = FAR_VA;
    r.gpr[10] = FAR_VA + 0x800;
    r.gpr[12] = loops[n].count;
    r.rip = USER_VA;
    r.cs = loops[n].bits32 ? (ring ? 0xBB : 0xB0) : ring ? 0x2B : 0x08;
    r.ss = ring ? 0x23 : 0x10;
    r.rflags = 0x202;
    r.rsp = FAR_VA + 0x800;
    cli();
    enter_run(&r, &percpu[me].enter_rsp);
    save_ymm(&result_run[me]);
    sti();
    out->run = result_run[me];
    if (loops[n].bits32) // the upper halves are undefined after 32-bit code, except in r8 to r15
        for (int i = 8; i < 15; i++)
            out->run.gpr[i] = (u32)out->run.gpr[i];
    for (int i = 0; i < 3; i++)
        for (u64 k = 0; k < 512; k++)
            out->page[i][k] = ((volatile u64 *)page_va[i])[k];
}

static u32 compare(const char *when) {
    static const char *const names[] = {"r15", "r14", "r13", "r12", "r11", "r10", "r9", "r8", "rdi", "rsi", "rbp", "rdx", "rcx", "rbx", "rax", "rip"};
    u32 bad = 0;
#define DIFFER(what, at, got, want)                                                                                                                                  \
    if (!bad++) {                                                                                                                                                    \
        lock(&print_lock);                                                                                                                                           \
        puts_("  first difference, "), puts_(when), puts_(": "), puts_(what), puts_(" "), putu(at), puts_(" is "), putu(got), puts_(", not "), putu(want), puts_("\n"); \
        unlock(&print_lock);                                                                                                                                         \
    }
    for (int i = 0; i < 16; i++)
        if ((&now.run.gpr[0])[i] != (&reference.run.gpr[0])[i])
            DIFFER(names[i], 0, (&now.run.gpr[0])[i], (&reference.run.gpr[0])[i]);
    if (now.run.rsp != reference.run.rsp)
        DIFFER("rsp", 0, now.run.rsp, reference.run.rsp);
    if ((now.run.rflags ^ reference.run.rflags) & 0x8D5)
        DIFFER("flags", 0, now.run.rflags, reference.run.rflags);
    for (int i = 0; i < 64; i++)
        if (((u64 *)now.run.ymm)[i] != ((u64 *)reference.run.ymm)[i])
            DIFFER("ymm part", i, ((u64 *)now.run.ymm)[i], ((u64 *)reference.run.ymm)[i]);
    for (int i = 0; i < 3; i++)
        for (int k = 0; k < 512; k++)
            if (now.page[i][k] != reference.page[i][k])
                DIFFER("memory, page and slot", i * 1000 + k, now.page[i][k], reference.page[i][k]);
    return bad;
}

static void rounds(u32 me, int n, u32 ring, bool move, const char *when, const char *result) {
    u32 wrong = 0;
    u64 faults = percpu[me].pf_count;
    moving = move;
    for (int r = 0; r < ROUNDS; r++) {
        run_loop(me, n, ring, &now);
        wrong += compare(when) != 0;
    }
    moving = 0;
    while (hot_phase) // the move that is under way
        pause();
    say(result, wrong, "");
    say("  page faults: ", percpu[me].pf_count - faults, "");
    fails += wrong != 0;
}

static void test_moves(u32 me, int n) {
    sti();
    if (me == 0) {
        for (u64 how = 0; !hot_stop; how++) {
            hot_phase = 1;
            if (moving)
                move_page(how % 32 == 31 ? 3 + (how / 32) % CODE_PAGES : how % 3, how / 3);
            hot_phase = 0;
            spin(20000);
        }
    } else if (me == 1) {
        run_loop(me, n, 0, &reference);
        rounds(me, n, 3, false, "ring 3, no moves", "wrong rounds in ring 3, no moves: ");
        rounds(me, n, 3, true, "ring 3", "wrong rounds in ring 3: ");
        rounds(me, n, 0, true, "ring 0", "wrong rounds in ring 0: ");
        hot_stop = 1;
    } else {
        while (!hot_stop)
            pause();
    }
    barrier();
    if (me == 0) {
        say("moves: ", moves, "");
        say("stores into a page already taken away: ", late_stores, "");
        say("stores without the dirty bit: ", lost_dirty, "");
        fails += (late_stores != 0) + (lost_dirty != 0);
    }
}

// The loop has a store to this variable on its stack, but never does it. Another CPU writes the variable: that value has to stay.
static void test_other_writer(u32 me) {
    volatile u32 *slot = (volatile u32 *)((u64)phys(page_frame[2][0]) + 0x800 + 24);
    sti();
    if (me == 0) {
        while (!hot_phase || slot[2] <= 260) // until the loop counts beside it: before that, the pages are being filled
            pause();
        u64 lost = 0, writes = 0;
        for (u32 i = 1; !hot_stop; i++) {
            *slot = i;
            shoot(HOT_VA); // the loop is left and entered again
            spin(20000);
            writes++;
            lost += *slot != i;
        }
        say("writes of another CPU: ", writes, "");
        say("  undone by the loop: ", lost, "");
        fails += lost != 0;
    } else if (me == 1) {
        hot_phase = 1;
        run_loop(me, OTHERS_SLOT, 3, &now);
        hot_stop = 1;
    }
    barrier();
}

// ---- fork, copy on write and exit on all CPUs, while new code keeps filling the code cache ----
// Each CPU has a process of its own. It forks: the child's tables are copied, the pages become read-only in both, the parent flushes its TLB and writes, the child runs on
// the next CPU, reads, writes and exits. Frames go back to a pool and come out again at once, as data or as page tables.
#define FORK_VA 0x40000000ULL
#define FORK_PAGES 4
#define CHURN_VA 0xFFFF900300000000ULL
#define CHURN_PAGES 1024
#define CHURN_BLOCKS 682 // in a page, of 6 bytes: mov $n, %eax; ret
typedef struct {
    u64 root, tables[3], *pte, value, id;
} Process;
extern char fork_user[], fork_user_end[];
static u64 pool[4096], pool_n, forks_done, cow_copies, cow_reuses;
static u32 frame_refs[1 << 20];
static volatile u32 pool_lock, fork_wrong;
static Process running[MAX_CPUS], mail[MAX_CPUS];
static volatile u32 mail_full[MAX_CPUS];

static u64 pool_get(void) {
    lock(&pool_lock);
    u64 f = pool_n ? pool[--pool_n] : 0;
    unlock(&pool_lock);
    if (!f)
        f = frame_alloc();
    frame_refs[f >> 12] = 1;
    return f;
}
static void pool_put(u64 f) {
    if (__atomic_sub_fetch(&frame_refs[f >> 12], 1, __ATOMIC_ACQ_REL))
        return;
    phys(f)[0] = POISON;
    lock(&pool_lock);
    pool[pool_n++] = f;
    unlock(&pool_lock);
}
static bool fork_fault(Frame *f, u32 me) {
    u64 va;
    __asm__ volatile("mov %%cr2, %0" : "=r"(va));
    if (va < FORK_VA + 4096 || va >= FORK_VA + 4096 * (1 + FORK_PAGES) || (f->err & 3) != 3) {
        say("page fault at address ", va, "");
        say("  error ", f->err, "");
        return false;
    }
    u64 *pte = running[me].pte + ((va >> 12) & 511), from = *pte & ADDR;
    if (__atomic_load_n(&frame_refs[from >> 12], __ATOMIC_ACQUIRE) == 1) {
        __atomic_fetch_or(pte, W, __ATOMIC_ACQ_REL);
        __atomic_fetch_add(&cow_reuses, 1, __ATOMIC_RELAXED);
        invlpg(va);
    } else {
        u64 to = pool_get();
        for (int k = 0; k < 512; k++)
            phys(to)[k] = phys(from)[k];
        *pte = to | P | W | U | NX;
        invlpg(va);
        pool_put(from);
        __atomic_fetch_add(&cow_copies, 1, __ATOMIC_RELAXED);
    }
    return true;
}
static void process_tables(Process *p, u64 id) {
    p->root = pool_get();
    for (int k = 0; k < 256; k++)
        phys(p->root)[k] = 0;
    for (int k = 256; k < 512; k++)
        phys(p->root)[k] = phys(boot_root)[k];
    for (int i = 0; i < 3; i++) {
        p->tables[i] = pool_get();
        for (int k = 0; k < 512; k++)
            phys(p->tables[i])[k] = 0;
    }
    phys(p->root)[(FORK_VA >> 39) & 511] = p->tables[0] | P | W | U;
    phys(p->tables[0])[(FORK_VA >> 30) & 511] = p->tables[1] | P | W | U;
    phys(p->tables[1])[(FORK_VA >> 21) & 511] = p->tables[2] | P | W | U;
    p->pte = phys(p->tables[2]);
    u64 code = pool_get(); // may have been code, data or a table of a process that is gone
    memcpy(phys(code), fork_user, (u64)(fork_user_end - fork_user));
    *(u64 *)((u8 *)phys(code) + 2) = p->id = id;
    p->pte[0] = code | P | U;
}
static void process_run(u32 me, u64 write, const char *who) {
    struct Run r;
    memset(&r, 0, sizeof r);
    r.gpr[8] = FORK_VA + 4096;
    r.gpr[9] = write;
    r.gpr[12] = FORK_PAGES;
    r.gpr[13] = running[me].value;
    r.rip = FORK_VA;
    r.cs = 0x2B;
    r.ss = 0x23;
    r.rflags = 0x202;
    cli();
    enter_run(&r, &percpu[me].enter_rsp);
    struct Run *o = &result_run[me];
    if (o->gpr[7] | o->gpr[5]) {
        lock(&print_lock);
        puts_("  "), puts_(who), puts_(" on CPU "), putu(me), puts_(": pages wrong before the write "), putu(o->gpr[7]), puts_(", after it "), putu(o->gpr[5]);
        puts_(", is "), putu(o->gpr[6]), puts_(", not "), putu(running[me].value), puts_(", fork "), putu(forks_done), puts_("\n");
        unlock(&print_lock);
        __atomic_fetch_add(&fork_wrong, 1, __ATOMIC_RELAXED);
    }
    if (o->gpr[4] != running[me].id) {
        say("  code of another process, number ", o->gpr[4], "");
        __atomic_fetch_add(&fork_wrong, 1, __ATOMIC_RELAXED);
    }
    running[me].value = write;
}
static void process_exit(Process *p) {
    for (int i = 0; i <= FORK_PAGES; i++)
        pool_put(__atomic_exchange_n(&p->pte[i], 0, __ATOMIC_ACQ_REL) & ADDR);
    for (int i = 2; i >= 0; i--)
        pool_put(p->tables[i]);
    pool_put(p->root);
}
static void run_child(u32 me) {
    if (!__atomic_load_n(&mail_full[me], __ATOMIC_ACQUIRE))
        return;
    Process parent = running[me], child = mail[me];
    __atomic_store_n(&mail_full[me], 0, __ATOMIC_RELEASE);
    running[me] = child;
    write_cr3(child.root);
    process_run(me, child.value ^ 0xC000000000000000ULL, "child");
    write_cr3(boot_root);
    process_exit(&child);
    running[me] = parent;
}
// Idle until a child is there, some calls deep: the way back needs return addresses from before the sleep.
static volatile u32 idle_depth;
static __attribute__((noinline)) u32 idle(u32 me, u32 deep) {
    if (deep) {
        u32 n = idle(me, deep - 1);
        idle_depth = n;
        return n + 1;
    }
    for (;;) {
        cli();
        if (__atomic_load_n(&mail_full[me], __ATOMIC_ACQUIRE))
            break;
        __asm__ volatile("sti; hlt");
    }
    sti();
    return 0;
}
static void churn(u64 *next) {
    for (int k = 0; k < 40; k++, ++*next) {
        u64 i = *next % (CHURN_PAGES * (u64)CHURN_BLOCKS), at = i / CHURN_BLOCKS * 4096 + i % CHURN_BLOCKS * 6;
        u32 got = ((u32(*)(void))(CHURN_VA + at))();
        CHECK(got == (u32)at, "a block of code gave another block's number", got);
    }
}
static void test_fork(u32 me) {
    u64 count = 60000 / ncpus;
    if (me == 0) {
        puts_("loop fork\n");
        on_fault = fork_fault;
        for (u64 i = 0; i < CHURN_PAGES; i++) {
            u64 f = frame_alloc();
            for (u32 k = 0; k < CHURN_BLOCKS; k++) {
                u8 *b = (u8 *)phys(f) + 6 * k;
                b[0] = 0xB8;
                *(u32 *)(b + 1) = (u32)(i * 4096 + 6 * k);
                b[5] = 0xC3;
            }
            *pte_slot(boot_root, CHURN_VA + i * 4096) = f | P | W;
        }
    }
    barrier();
    Process *p = &running[me];
    process_tables(p, me + 1);
    p->value = (u64)(me + 1) << 32;
    for (int i = 1; i <= FORK_PAGES; i++) {
        u64 f = pool_get();
        phys(f)[0] = p->value;
        p->pte[i] = f | P | W | U | NX;
    }
    barrier();
    u64 next = (u64)me * CHURN_PAGES / ncpus * CHURN_BLOCKS;
    for (u64 n = 0; n < count; n++) {
        churn(&next);
        write_cr3(p->root);
        process_run(me, (u64)(me + 1) << 32 | (n * 2 + 1), "parent before fork");
        Process child;
        process_tables(&child, (u64)(me + 1) << 48 | (n + 1));
        for (int i = 1; i <= FORK_PAGES; i++) {
            __atomic_fetch_and(&p->pte[i], ~W, __ATOMIC_ACQ_REL); // `lock and`, as ptep_set_wrprotect
            u64 e = p->pte[i];
            __atomic_fetch_add(&frame_refs[(e & ADDR) >> 12], 1, __ATOMIC_ACQ_REL);
            child.pte[i] = e;
        }
        child.value = p->value;
        write_cr3(p->root); // the flush at the end of fork
        u32 to = (me + 1) % ncpus;
        while (__atomic_load_n(&mail_full[to], __ATOMIC_ACQUIRE))
            pause(); // that CPU is not done with the last one
        mail[to] = child;
        __atomic_store_n(&mail_full[to], 1, __ATOMIC_RELEASE);
        if (to != me)
            send_ipi(to, V_IPI);
        process_run(me, (u64)(me + 1) << 32 | (n * 2 + 2), "parent after fork");
        write_cr3(boot_root);
        CHECK(idle(me, 12) == 12, "calls after hlt", 0); // each CPU sends one child and gets one
        run_child(me);
        __atomic_fetch_add(&forks_done, 1, __ATOMIC_RELAXED);
    }
    barrier();
    if (me == 0) {
        say("forks: ", forks_done, "");
        say("  pages copied: ", cow_copies, "");
        say("  pages reused: ", cow_reuses, "");
        say("  frames taken: ", (next_frame - (32ULL << 20)) >> 12, "");
        CHECK(!fork_wrong, "processes that saw a wrong page", fork_wrong);
    }
}

static void test_hot_loops(u32 me) {
    u32 n = inl(0xF7);
    // Handlers get stacks of their own: a loop of ring 0 has its stack on a page that goes away.
    static u8 stacks[MAX_CPUS][3][16384] __attribute__((aligned(16)));
    for (int i = 0; i < 3; i++)
        tss[me].ist[i] = (u64)stacks[me][i] + sizeof stacks[me][i];
    if (n >= N_LOOPS) {
        if (me == 0) {
            idt[14].ist = 1;
            idt[V_IPI].ist = 2;
            idt[V_LEAVE].ist = 3;
            on_leave = hot_leave;
        }
        barrier();
        test_fork(me);
        return;
    }
    if (me == 0) {
        gdt[22] = 0x00CF9A000000FFFFULL; // 0xB0 kernel code, 32-bit
        gdt[23] = 0x00CFFA000000FFFFULL; // 0xB8 user code, 32-bit
        idt[14].ist = 1;
        idt[V_IPI].ist = 2;
        idt[V_LEAVE].ist = 3;
        for (int i = 0; i < MOVABLE; i++) {
            page_frame[i][0] = frame_alloc();
            page_frame[i][1] = frame_alloc();
            page_pte[i] = pte_slot(boot_root, page_va[i]);
        }
        u64 size = loops[n].end - loops[n].code;
        for (int i = 0; i < CODE_PAGES; i++)
            if (size > 4096 * i)
                memcpy(phys(page_frame[3 + i][0]), loops[n].code + 4096 * i, size - 4096 * i > 4096 ? 4096 : size - 4096 * i);
        for (int i = 0; i < MOVABLE; i++)
            *page_pte[i] = page_frame[i][0] | P | U | (i < 3 ? W | NX : 0);
        on_fault = hot_fault;
        on_leave = hot_leave;
        lock(&print_lock);
        puts_("loop "), puts_(loops[n].name), puts_("\n");
        unlock(&print_lock);
    }
    barrier();
    if (n == OTHERS_SLOT)
        test_other_writer(me);
    else
        test_moves(me, n);
}
