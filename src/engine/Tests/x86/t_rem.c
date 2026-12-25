// fprem and fprem1 against a remainder made of integers: random operands, multiples and near multiples of the divisor, zeroes and both signs.
// With VAG_X87_MODE=fast the same answers have to come from the translated code, which 32-bit systems use.
#include "flatlibc.h"

typedef uint64_t u64;
typedef uint32_t u32;
#define ONE (1ull << 52)

static double dbl(u64 u) { double d; memcpy(&d, &u, 8); return d; }
static u64 bits(double d) { u64 u; memcpy(&u, &d, 8); return u; }
static u64 x = 88172645463325252ull;
static u64 rnd(void) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return x; }

static double rem(double a, double b, int nearest, u32 *sw) {
    uint16_t s;
    if (nearest) __asm__ volatile("fldl %2\n fldl %0\n fprem1\n fnstsw %1\n fstpl %0\n fstp %%st(0)" : "+m"(a), "=a"(s) : "m"(b));
    else __asm__ volatile("fldl %2\n fldl %0\n fprem\n fnstsw %1\n fstpl %0\n fstp %%st(0)" : "+m"(a), "=a"(s) : "m"(b));
    *sw = s;
    return a;
}

// Normal numbers or zero, b not 0, exponents less than 63 apart.
static double exact(double a, double b, int nearest, u32 *q3) {
    u64 ua = bits(a), ub = bits(b), sign = ua >> 63, q = 0;
    int ea = ua >> 52 & 2047, eb = ub >> 52 & 2047, e = ea;
    u64 r = (ua & (ONE - 1)) | ONE, mb = (ub & (ONE - 1)) | ONE;
    *q3 = 0;
    if (!(ua << 1)) return a;
    if (ea >= eb) {
        for (int i = ea - eb;; i--) {
            q <<= 1;
            if (r >= mb) { r -= mb; q |= 1; }
            if (!i) break;
            r <<= 1;
        }
        e = eb;
        if (nearest && (2 * r > mb || (2 * r == mb && (q & 1)))) { r = mb - r; sign ^= 1; q++; }
    } else if (nearest && eb - ea == 1 && r > mb) { r = 2 * mb - r; sign ^= 1; q++; }
    *q3 = q & 7;
    if (!r) return dbl(ua >> 63 << 63);
    while (!(r >> 52)) { r <<= 1; e--; }
    return dbl(sign << 63 | (u64)e << 52 | (r & (ONE - 1)));
}

int flat_main(unsigned long a0, unsigned long a1) {
    uint16_t cw = 0x27f; // as Windows sets it: 53 bits, everything masked
    __asm__ volatile("fninit\n fldcw %0" : : "m"(cw));
    for (int nearest = 0; nearest < 2; nearest++) {
        u32 wrong = 0, flags = 0;
        u64 hash = 0xcbf29ce484222325ull;
        for (int i = 0; i < 400000; i++) {
            double a, b;
            switch (i % 5) {
            case 0: b = (1 + rnd() % 999) / 100.0; a = b * (double)(rnd() % 5000); break;
            case 1: b = (1 + rnd() % 999) / 1000.0; a = (double)(rnd() % 100000) / 100.0; break;
            case 2:
                a = dbl((rnd() & 0x800fffffffffffffull) | (u64)(1000 + rnd() % 60) << 52);
                b = dbl((rnd() & 0x800fffffffffffffull) | (u64)(1000 + rnd() % 60) << 52);
                break;
            case 3: b = (double)(1 + rnd() % 1000); a = (double)(rnd() % 100000000) - 5e7; break;
            default: b = (1 + rnd() % 999) / 8.0; a = -b * (double)(rnd() % 4000) / 2; // exact halves
            }
            u32 sw, q;
            double r = rem(a, b, nearest, &sw), e = exact(a, b, nearest, &q);
            u32 got = (sw >> 8 & 1) << 2 | (sw >> 14 & 1) << 1 | (sw >> 9 & 1);
            hash = (hash ^ bits(r) ^ got) * 0x100000001b3ull;
            if (bits(r) != bits(e)) {
                if (!wrong++) printf("%016lx rem %016lx gave %016lx, right is %016lx\n", (long)bits(a), (long)bits(b), (long)bits(r), (long)bits(e));
            } else if (got != q || (sw & 0x400)) flags++;
        }
        printf("%s: wrong %d, wrong flags %d, %016lx\n", nearest ? "fprem1" : "fprem", wrong, flags, (long)hash);
    }
    return 0;
}
