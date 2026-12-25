#!/usr/bin/env python3
"""Generates vex_forms.s: one function per form of the AVX, AVX2, FMA, F16C and BMI instructions, for vex_driver.c.
Every instruction comes with separate registers, with the destination equal to each source, and with a memory operand:
a translation that writes the destination before it has read a source is right in the first form and wrong in the others."""
import sys

forms = []  # (name, body)
V3 = [(0, 1, 2), (2, 1, 2), (1, 1, 2), (0, 1, 1), (1, 1, 1), (8, 9, 10), (10, 9, 10), (9, 9, 10), (3, 12, 3)]  # d, n, s
V2 = [(0, 1), (1, 1), (9, 10), (10, 10), (3, 12)]
V4 = [(0, 1, 2, 3), (1, 1, 2, 3), (2, 1, 2, 3), (3, 1, 2, 3), (0, 1, 1, 3), (0, 1, 2, 2), (0, 1, 2, 1), (1, 1, 1, 1), (2, 1, 2, 2),
      (1, 1, 2, 1), (3, 1, 3, 3), (8, 9, 10, 11), (11, 9, 10, 11), (10, 9, 10, 11), (9, 9, 10, 11)]
MEM = "32(%r15)"
W = {"x": 16, "y": 32}


def add(body):
    forms.append((body, body))


def three(ops, widths="xy", imms=(None,), src="same", mem=True):
    for op in ops.split():
        for w in widths:
            for imm in imms:
                i = "" if imm is None else f"${imm},"
                for d, n, s in V3:
                    add(f"{op} {i}%{w if src == 'same' else 'x'}mm{s},%{w}mm{n},%{w}mm{d}")
                if mem:
                    add(f"{op} {i}{MEM},%{w}mm1,%{w}mm0")
                    add(f"{op} {i}{MEM},%{w}mm9,%{w}mm9")


def two(ops, widths="xy", imms=(None,), src="same", mem=True, dst="same"):
    for op in ops.split():
        for w in widths:
            for imm in imms:
                i = "" if imm is None else f"${imm},"
                for d, s in V2:
                    add(f"{op} {i}%{w if src == 'same' else 'x'}mm{s},%{w if dst == 'same' else 'x'}mm{d}")
                if mem:
                    add(f"{op} {i}{MEM},%{w if dst == 'same' else 'x'}mm0")


for t in ("ps", "pd", "ss", "sd"):
    w = "xy" if t[0] == "p" else "x"
    three(" ".join(f"v{o}{t}" for o in "add sub mul div min max".split()), w)
    three(f"vcmp{t}", w, range(32))
    if t[0] == "p":
        three(" ".join(f"v{o}{t}" for o in "and andn or xor hadd hsub addsub unpckl unpckh".split()), w)
        two(f"vsqrt{t}", w)
        two(f"vround{t}", w, (0, 1, 2, 3, 4, 8, 12))
        three(f"vshuf{t}", w, (0, 1, 2, 5, 0x1B, 0x4E, 0x93, 0xE4, 0xFF))
        three(f"vblend{t}", w, (0, 1, 2, 3, 5, 6, 9, 10, 15) + ((0x5A, 0xF0, 0xFF) if t == "ps" else ()))
        two(f"vpermil{t}", w, (0, 1, 2, 3, 5, 10, 15) + ((0x1B, 0x4E, 0xE4, 0xFF) if t == "ps" else ()))
        three(f"vpermil{t}", w)
    else:
        three(f"vsqrt{t}", w)
        three(f"vround{t}", w, (0, 1, 2, 3, 4))
for f in ("fmadd", "fmsub", "fnmadd", "fnmsub", "fmaddsub", "fmsubadd"):
    for o in ("132", "213", "231"):
        three(f"v{f}{o}ps v{f}{o}pd")
        if f in ("fmadd", "fmsub", "fnmadd", "fnmsub"):
            three(f"v{f}{o}ss v{f}{o}sd", "x")
three("vdpps", "xy", (0xFF, 0x7F, 0x31, 0xF1, 0x5A, 0x0F, 0xF0))
three("vdppd", "x", (0x33, 0x31, 0x13, 0x21))
three("vinsertps", "x", (0, 0x10, 0x4E, 0x9A, 0xF3), mem=False)

three("vpaddb vpaddw vpaddd vpaddq vpsubb vpsubw vpsubd vpsubq vpaddsb vpaddsw vpaddusb vpaddusw vpsubsb vpsubsw vpsubusb vpsubusw "
      "vpmullw vpmulld vpmulhw vpmulhuw vpmulhrsw vpmuludq vpmuldq vpmaddwd vpmaddubsw vpavgb vpavgw vpsadbw "
      "vpminsb vpminsw vpminsd vpminub vpminuw vpminud vpmaxsb vpmaxsw vpmaxsd vpmaxub vpmaxuw vpmaxud "
      "vpsignb vpsignw vpsignd vpcmpeqb vpcmpeqw vpcmpeqd vpcmpeqq vpcmpgtb vpcmpgtw vpcmpgtd vpcmpgtq vpshufb "
      "vpunpcklbw vpunpcklwd vpunpckldq vpunpcklqdq vpunpckhbw vpunpckhwd vpunpckhdq vpunpckhqdq "
      "vpacksswb vpackssdw vpackuswb vpackusdw vphaddw vphaddd vphaddsw vphsubw vphsubd vphsubsw "
      "vpand vpandn vpor vpxor vpsllvd vpsrlvd vpsravd")
for op in ("vpsllvq", "vpsrlvq"):  # counts from 0 to 127: Rosetta only looks at the low half of a count, the SDM at all of it
    for w in "xy":
        for d, n, s in V3:
            add([f"vpsrlq $57,%{w}mm{s},%{w}mm{s}", f"{op} %{w}mm{s},%{w}mm{n},%{w}mm{d}"])
        add([f"vpsrlq $57,%{w}mm2,%{w}mm2", f"vmovdqu %{w}mm2,{MEM}", f"{op} {MEM},%{w}mm1,%{w}mm0"])
three("vpermd vpermps", "y")
three("vpsllw vpslld vpsllq vpsrlw vpsrld vpsrlq vpsraw vpsrad", "xy", src="xmm")
two("vpsllw vpslld vpsllq vpsrlw vpsrld vpsrlq vpsraw vpsrad", "xy", (0, 1, 7, 15, 16, 31, 32, 63, 64, 255), mem=False)
two("vpslldq vpsrldq", "xy", (0, 1, 4, 8, 15, 16, 200), mem=False)
two("vpabsb vpabsw vpabsd vmovshdup vmovsldup vmovddup")
two("vpshufd vpshufhw vpshuflw", "xy", (0, 0x1B, 0x4E, 0x93, 0xB1, 0xE4, 0xFF))
three("vpalignr", "xy", (0, 1, 4, 8, 15, 16, 20, 32))
three("vpblendw", "xy", (0, 1, 0x55, 0xAA, 0xF0, 0xCC, 0xFF))
three("vpblendd", "xy", (0, 1, 5, 10, 0xF0, 0x3C, 0xFF))
three("vmpsadbw", "xy", (0, 1, 2, 5, 0x3F))
three("vperm2f128 vperm2i128", "y", (0, 1, 2, 3, 0x12, 0x13, 0x20, 0x21, 0x30, 0x31, 0x08, 0x80, 0x28, 0x83, 0x88))
two("vpermq vpermpd", "y", (0, 0x1B, 0x4E, 0x93, 0xB1, 0xD8, 0xE4, 0xFF))
three("vinsertf128 vinserti128", "y", (0, 1), src="xmm")
two("vextractf128 vextracti128", "y", (0, 1), mem=False, dst="xmm")
two("vpmovzxbw vpmovzxbd vpmovzxbq vpmovzxwd vpmovzxwq vpmovzxdq vpmovsxbw vpmovsxbd vpmovsxbq vpmovsxwd vpmovsxwq vpmovsxdq", src="xmm")
two("vpbroadcastb vpbroadcastw vpbroadcastd vpbroadcastq vbroadcastss", src="xmm")
two("vbroadcastsd", "y", src="xmm")
for op in ("vblendvps", "vblendvpd", "vpblendvb"):
    for w in "xy":
        for d, n, s, k in V4:
            add(f"{op} %{w}mm{k},%{w}mm{s},%{w}mm{n},%{w}mm{d}")
        add(f"{op} %{w}mm3,{MEM},%{w}mm1,%{w}mm0")
        add(f"{op} %{w}mm1,{MEM},%{w}mm1,%{w}mm1")

# Conversions
two("vcvtdq2ps vcvtps2dq vcvttps2dq")
two("vcvtdq2pd vcvtps2pd vcvtph2ps", src="xmm")
for w, x in (("x", "x"), ("y", "y")):
    for d, s in V2:
        for op in ("vcvtpd2ps", "vcvtpd2dq", "vcvttpd2dq"):
            add(f"{op}{w} %{w}mm{s},%xmm{d}")
        for i in range(5):
            add(f"vcvtps2ph ${i},%{w}mm{s},%xmm{d}")
three("vcvtss2sd vcvtsd2ss", "x")
for t in ("ss", "sd"):
    for r in ("%eax", "%rax"):
        s = "q" if r[1] == "r" else "l"
        for d, n in V2:
            add(f"vcvtsi2{t}{s} {r},%xmm{n},%xmm{d}")
        add(f"vcvt{t}2si %xmm1,{r}")
        add(f"vcvtt{t}2si %xmm1,{r}")
    for c in ("vcomi", "vucomi"):
        add([f"{c}{t} %xmm2,%xmm1", "pushfq", "popq %rbx", "andl $0x45,%ebx"])
for w in "xy":
    for c in ("vptest", "vtestps", "vtestpd"):
        add([f"{c} %{w}mm2,%{w}mm1", "pushfq", "popq %rbx", "andl $0x41,%ebx"])
        add([f"{c} %{w}mm1,%{w}mm1", "pushfq", "popq %rbx", "andl $0x41,%ebx"])
    for c in ("vpmovmskb", "vmovmskps", "vmovmskpd"):
        add(f"{c} %{w}mm1,%eax")

# Moves
three("vmovhlps vmovlhps vmovss vmovsd", "x", mem=False)
for op in ("vmovhps", "vmovlps", "vmovhpd", "vmovlpd"):
    add(f"{op} {MEM},%xmm1,%xmm0")
    add(f"{op} {MEM},%xmm1,%xmm1")
    add(f"{op} %xmm1,{MEM}")
for op in ("vmovups", "vmovupd", "vmovdqu", "vmovaps", "vmovdqa"):
    for w in "xy":
        for d, s in V2:
            add(f"{op} %{w}mm{s},%{w}mm{d}")
        add(f"{op} %{w}mm1,{MEM}")
        add(f"{op} {MEM},%{w}mm0")
for op in ("vmaskmovps", "vmaskmovpd", "vpmaskmovd", "vpmaskmovq"):
    for w in "xy":
        for d, k in V2:
            add(f"{op} {MEM},%{w}mm{k},%{w}mm{d}")
            add(f"{op} %{w}mm{d},%{w}mm{k},{MEM}")
for sz, n in (("b", 16), ("w", 8), ("d", 4), ("q", 2)):
    for i in range(n):
        r = "%rax" if sz == "q" else "%eax"
        add(f"vpextr{sz} ${i},%xmm1,{r}")
        add(f"vpinsr{sz} ${i},{r},%xmm1,%xmm0")
        add(f"vpinsr{sz} ${i},{r},%xmm1,%xmm1")
for a in ("vmovd %eax,%xmm0", "vmovq %rax,%xmm0", "vmovd %xmm1,%eax", "vmovq %xmm1,%rax", "vmovq %xmm1,%xmm0", "vmovq %xmm1,%xmm1", "vzeroupper", "vzeroall",
          f"vmovss {MEM},%xmm0", f"vmovsd {MEM},%xmm0", f"vmovq {MEM},%xmm0", f"vbroadcastf128 {MEM},%ymm0", f"vbroadcasti128 {MEM},%ymm0",
          f"vlddqu {MEM},%ymm0", "vphminposuw %xmm1,%xmm0", "vphminposuw %xmm1,%xmm1"):
    add(a)
three("vaesenc vaesenclast vaesdec vaesdeclast", "x")
two("vaesimc", "x")
two("vaeskeygenassist", "x", (0, 1, 0x36))
three("vpclmulqdq", "x", (0, 1, 0x10, 0x11))

# Gathers: the index register is masked to the buffer first; mask, index and destination have to differ.
for op, iw in (("vpgatherdd", "s"), ("vgatherdps", "s"), ("vpgatherdq", "x"), ("vgatherdpd", "x"), ("vpgatherqq", "s"), ("vgatherqpd", "s")):
    for w in "xy":
        i = w if iw == "s" else "x"
        add([f"vpand {288 if 'gatherq' in op else 256}(%r15),%{i}mm2,%{i}mm2", f"{op} %{w}mm3,(%r15,%{i}mm2,4),%{w}mm0"])

# BMI
for s, regs in (("q", ("%rax", "%rbx", "%rcx")), ("l", ("%eax", "%ebx", "%ecx"))):
    a, b, c = regs
    for d in regs:
        for op, m in (("andn", 0x8C1), ("bextr", 0x841), ("bzhi", 0x8C1), ("pdep", 0), ("pext", 0), ("shlx", 0), ("shrx", 0), ("sarx", 0)):
            for x, y in ((b, c), (c, b), (b, b)):
                add([f"{op}{s} {x},{y},{d}", "pushfq", f"popq %rsi", f"andl ${m},%esi"])
        for op in ("blsi", "blsr", "blsmsk"):
            add([f"{op}{s} {b},{d}", "pushfq", "popq %rsi", "andl $0x8C1,%esi"])
        for op in ("tzcnt", "lzcnt"):
            add([f"{op}{s} {b},{d}", "pushfq", "popq %rsi", "andl $0x41,%esi"])
        add(f"rorx{s} $7,{b},{d}")
    for lo, hi in ((a, b), (b, a), (b, c), (c, b)):
        add([f"mov{s} {c},{'%rdx' if s == 'q' else '%edx'}", f"mulx{s} {a},{lo},{hi}"])

out = [".text", ".p2align 4"]
for i, (name, body) in enumerate(forms):
    out.append(f"vf{i}:")
    out += ["  " + l for l in (body if isinstance(body, list) else [body])] + ["  retq"]
out += [".globl _vex_call", ".p2align 4", "_vex_call:",  # (form, state): ymm0-15 at 0, rax rbx rcx at 512, buffer at 1024
        "  pushq %rbx", "  pushq %rbp", "  pushq %r12", "  pushq %r15", "  movq %rsi,%rbp", "  movq %rdi,%r12", "  leaq 1024(%rsi),%r15"]
out += [f"  vmovups {32 * i}(%rbp),%ymm{i}" for i in range(16)]
out += ["  movq 512(%rbp),%rax", "  movq 520(%rbp),%rbx", "  movq 528(%rbp),%rcx", "  xorl %esi,%esi", "  callq *%r12"]
out += [f"  vmovups %ymm{i},{32 * i}(%rbp)" for i in range(16)]
out += ["  movq %rax,512(%rbp)", "  movq %rbx,520(%rbp)", "  movq %rcx,528(%rbp)", "  movq %rsi,536(%rbp)", "  vzeroupper",
        "  popq %r15", "  popq %r12", "  popq %rbp", "  popq %rbx", "  retq", ".cstring"]
for i, (name, _) in enumerate(forms):
    out.append(f'vn{i}: .asciz "{name if isinstance(name, str) else "; ".join(name)}"')
out += [".data", ".p2align 3", ".globl _vex_table", "_vex_table:"]
for i in range(len(forms)):
    out.append(f"  .quad vf{i}, vn{i}")
out.append("  .quad 0, 0")
open(sys.argv[1], "w").write("\n".join(out) + "\n")
print(len(forms), "forms")
