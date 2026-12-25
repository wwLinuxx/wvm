// Runs every form of gen_vex.py with the same deterministic inputs and prints a hash of all registers and the buffer for each.
// The transcripts of the engine and of Rosetta have to be equal. `flat_main(form + 1, 1)` prints each round of one form.
#include "flatlibc.h"

typedef struct {
    uint32_t y[16][8];
    uint64_t r[4];
    uint8_t pad[1024 - 512 - 32];
    uint32_t buf[128];
} State;
typedef struct {
    const void *entry;
    const char *name;
} Form;
extern const Form vex_table[];
extern void vex_call(const void *form, State *st);
static State st __attribute__((aligned(64)));
static uint64_t rng;

static uint64_t rnd(void) {
    rng ^= rng << 13;
    rng ^= rng >> 7;
    return rng ^= rng << 17;
}
static uint32_t value(int kind) {
    // No signalling NaNs and one quiet NaN: which of two payloads survives is not what this test is about.
    static const uint32_t f[] = {0, 0x80000000, 0x3f800000, 0xbf800000, 0x7f800000, 0xff800000, 0xffc00000, 0x40000000, 0x3f000000, 0x4f000000};
    uint64_t v = rnd();
    if (kind == 0)
        return (uint32_t)v;
    if (kind == 1 && (v & 3) == 0)
        return f[(v >> 8) % (sizeof f / sizeof f[0])];
    if (kind == 1)
        return ((uint32_t)(v >> 32) & 0x807fffff) | (uint32_t)(112 + (v >> 16) % 32) << 23;
    return (v & 7) ? (uint32_t)(v >> 32) & 0x1f001f1f : 0;
}
static void fill(uint32_t *p, int words, int kind) {
    static const uint32_t d[] = {0, 0x80000000, 0x3ff00000, 0xbff00000, 0x7ff00000, 0xfff00000, 0xfff80000, 0x40000000};
    for (int i = 0; i < words; i += 2) {
        if (kind < 3) {
            p[i] = value(kind);
            p[i + 1] = value(kind);
            continue;
        }
        uint64_t v = rnd();
        bool special = (v & 3) == 0;
        p[i] = special ? 0 : (uint32_t)rnd();
        p[i + 1] = special ? d[(v >> 8) & 7] : ((uint32_t)(v >> 32) & 0x800fffff) | (uint32_t)(1008 + (v >> 16) % 32) << 20;
    }
}

int flat_main(unsigned long a0, unsigned long a1) {
    int count = 0;
    for (const Form *f = vex_table; f->entry; f++, count++) {
        if (a0 && a0 != (unsigned long)count + 1)
            continue;
        uint64_t h = 0xcbf29ce484222325;
        for (int round = 0; round < 48; round++) {
            rng = 0x9E3779B97F4A7C15ull * (round + 1);
            int kind = round & 3;
            fill(&st.y[0][0], 16 * 8, kind);
            fill(st.buf, 128, kind);
            if (round % 6 == 5) // equal sources, for the comparisons
                memcpy(st.y[2], st.y[1], 32), memcpy(st.y[10], st.y[9], 32);
            for (int i = 0; i < 16; i++)
                st.buf[64 + i] = i < 8 || !(i & 1) ? 63 : 0; // the index masks of the gathers, for 32-bit and 64-bit indices
            for (int i = 0; i < 3; i++)
                st.r[i] = (round & 1) ? rnd() : rnd() & 0x3f;
            st.r[3] = 0;
            vex_call(f->entry, &st);
            const uint32_t *w = (const uint32_t *)&st;
            for (unsigned i = 0; i < sizeof st / 4; i++)
                h = (h ^ w[i]) * 0x100000001b3;
            if (a0 && a1) {
                printf("round %d ", round);
                for (int r = 0; r < 4; r++) {
                    printf(" y%d", r);
                    for (int i = 0; i < 8; i++)
                        printf(" %08x", st.y[r][i]);
                }
                printf(" r %lx %lx %lx %lx\n", st.r[0], st.r[1], st.r[2], st.r[3]);
            }
        }
        printf("%d %016lx %s\n", count + 1, h, f->name);
    }
    printf("%d forms\n", count);
    return 0;
}
