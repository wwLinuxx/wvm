// The loops of hot.c, and the way into and out of them. AT&T syntax. Each loop starts at a page of its own, is copied to user pages and ends with `int $66`.
// On entry: rdi and rsi two data pages 64 KiB apart, rsp and rbp in the middle of the second one, rcx the count. All other registers hold a pattern that must survive.
.text
// enter_run(run, &saved): loads all registers from a struct Run and goes to its rip in its ring. Comes back through leave_user.
.globl _enter_run
_enter_run:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rsp, (%rsi)
    fninit
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vmovdqu 32*\n(%rdi), %ymm\n
    .endr
    pushq 664(%rdi) // ss, rsp, rflags, cs, rip
    pushq 656(%rdi)
    pushq 648(%rdi)
    pushq 640(%rdi)
    pushq 632(%rdi)
    testb $3, 640(%rdi)
    jz 1f
    swapgs
1:  movq 512(%rdi), %r15
    movq 520(%rdi), %r14
    movq 528(%rdi), %r13
    movq 536(%rdi), %r12
    movq 544(%rdi), %r11
    movq 552(%rdi), %r10
    movq 560(%rdi), %r9
    movq 568(%rdi), %r8
    movq 584(%rdi), %rsi
    movq 592(%rdi), %rbp
    movq 600(%rdi), %rdx
    movq 608(%rdi), %rcx
    movq 616(%rdi), %rbx
    movq 624(%rdi), %rax
    movq 576(%rdi), %rdi
    iretq
.globl _save_ymm
_save_ymm:
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vmovdqu %ymm\n, 32*\n(%rdi)
    .endr
    ret

.macro LOOP name
    .p2align 12
    .globl _loop_\name, _loop_\name\()_end
    _loop_\name:
.endm
.macro DONE name
    int $66
    _loop_\name\()_end:
.endm

// ---- Variables on the stack ----
LOOP stack64
1:  movq 8(%rsp), %rax
    addq $1, %rax
    movq %rax, 8(%rsp)
    movq 16(%rsp), %rdx
    addq %rax, %rdx
    movq %rdx, 16(%rsp)
    addl $2, 24(%rsp)
    addq $3, 32(%rsp)
    decq %rcx
    jnz 1b
DONE stack64
.code32
LOOP stack32
1:  movl -4(%ebp), %eax
    addl $1, %eax
    movl %eax, -4(%ebp)
    addl $2, -8(%ebp)
    addl $3, -12(%ebp)
    movl -16(%ebp), %edx
    addl %eax, %edx
    movl %edx, -16(%ebp)
    addl %edx, -20(%ebp)
    addl $5, -24(%ebp)
    decl %ecx
    jnz 1b
DONE stack32
.code64

// ---- An array, over a page boundary: rcx passes over 256 numbers from the middle of the first page ----
LOOP array64
    movq %rcx, %rdx
2:  leaq 3072(%rdi), %rax
    movl $256, %ecx
1:  movq (%rax), %rbx
    addq $1, %rbx
    movq %rbx, (%rax)
    addq $8, %rax
    decl %ecx
    jnz 1b
    decq %rdx
    jnz 2b
DONE array64
.code32
LOOP array32
    movl %ecx, %edx
2:  leal 3072(%edi), %eax
    movl $256, %ecx
1:  addl $1, (%eax)
    addl $4, %eax
    decl %ecx
    jnz 1b
    decl %edx
    jnz 2b
DONE array32
.code64
LOOP twoarrays
    movq %rcx, %rdx
2:  leaq 3072(%rdi), %rax
    leaq 1024(%rsi), %rbx
    movl $256, %ecx
1:  movq (%rax), %r8
    movq (%rbx), %r9
    addq %r8, %r9
    movq %r9, (%rax)
    addq $8, %rax
    addq $8, %rbx
    decl %ecx
    jnz 1b
    decq %rdx
    jnz 2b
DONE twoarrays

// ---- Copies as memcpy does them, back and forth, one added in each pass so that a lost piece stays visible ----
LOOP copyymm
    vpcmpeqd %ymm2, %ymm2, %ymm2
    movq %rcx, %rdx
    movq %rdi, %r8
    movq %rsi, %r9
2:  movq %r8, %rax
    movq %r9, %rbx
    movl $64, %ecx
1:  vmovdqu (%rax), %ymm0
    vmovdqu 32(%rax), %ymm1
    vpsubq %ymm2, %ymm0, %ymm0
    vpsubq %ymm2, %ymm1, %ymm1
    vmovdqu %ymm0, (%rbx)
    vmovdqu %ymm1, 32(%rbx)
    addq $64, %rax
    addq $64, %rbx
    decl %ecx
    jnz 1b
    xchgq %r8, %r9
    decq %rdx
    jnz 2b
DONE copyymm

// ---- 256-bit registers whose upper halves stay in ARM registers ----
LOOP ymm4
1:  vpaddq (%rdi), %ymm9, %ymm8
    vmovdqu %ymm8, (%rdi)
    vpaddq %ymm8, %ymm10, %ymm10
    vpaddq 32(%rsi), %ymm11, %ymm11
    decq %rcx
    jnz 1b
DONE ymm4
LOOP ymm8
1:  vpaddq (%rdi), %ymm8, %ymm8
    vpaddq 32(%rdi), %ymm9, %ymm9
    vpaddq 64(%rdi), %ymm10, %ymm10
    vpaddq 96(%rdi), %ymm11, %ymm11
    vpaddq (%rsi), %ymm12, %ymm12
    vpaddq 32(%rsi), %ymm13, %ymm13
    vpaddq 64(%rsi), %ymm14, %ymm14
    vpaddq %ymm8, %ymm15, %ymm15
    vpaddq %ymm12, %ymm15, %ymm15
    vmovdqu %ymm15, 128(%rdi)
    decq %rcx
    jnz 1b
DONE ymm8

// ---- x87 ----
LOOP x87
    fld1
    fstpl (%rdi)
    fld1
    fadd %st(0), %st
    fstpl 8(%rsi)
    fldz
    fld1
1:  fldl (%rdi)
    fadd %st(1), %st
    fstpl (%rdi)
    fldl 8(%rsi)
    faddp %st, %st(2)
    decq %rcx
    jnz 1b
    fstp %st(0)
    fstpl 64(%rdi)
    fnstsw %ax
    movzwl %ax, %eax
DONE x87
.code32
LOOP x87_32
    fld1
    fstpl (%edi)
    fld1
    fadd %st(0), %st
    fstpl 8(%esi)
    fldz
    fld1
1:  fldl (%edi)
    fadd %st(1), %st
    fstpl (%edi)
    fldl 8(%esi)
    faddp %st, %st(2)
    decl %ecx
    jnz 1b
    fstp %st(0)
    fstpl 64(%edi)
    fnstsw %ax
    movzwl %ax, %eax
DONE x87_32
.code64

// ---- Loads that do not change in the loop ----
LOOP invariant64
    movq $1, 8(%rsi)
    movq $2, 16(%rsi)
    movq $3, 24(%rsi)
1:  movq 8(%rsi), %rax
    addq %rax, (%rdi)
    movq 16(%rsi), %rdx
    addq %rdx, 64(%rdi)
    movq 24(%rsi), %rbx
    addq %rbx, 128(%rdi)
    decq %rcx
    jnz 1b
DONE invariant64
.code32
LOOP invariant32
    movl $1, 8(%esi)
    movl $2, 16(%esi)
    movl $3, 24(%esi)
1:  movl 8(%esi), %eax
    addl %eax, (%edi)
    movl 16(%esi), %edx
    addl %edx, 64(%edi)
    movl 24(%esi), %ebx
    addl %ebx, 128(%edi)
    decl %ecx
    jnz 1b
DONE invariant32
.code64
LOOP constant
1:  movdqa 3f(%rip), %xmm1
    paddq (%rdi), %xmm1
    movdqu %xmm1, (%rdi)
    decq %rcx
    jnz 1b
    int $66
    .p2align 12
3:  .quad 5, 7
DONE constant

// ---- Calls out of the loop ----
LOOP call64 // the called part only reads: tier 2 takes no other into a loop
1:  addq $1, (%rdi)
    call 3f
    movq %rax, 8(%rdi)
    decq %rcx
    jnz 1b
    int $66
3:  movq 8(%rdi), %rax
    addq $3, %rax
    addq (%rsi), %rax
    ret
DONE call64
.code32
LOOP call32
1:  addl $1, (%edi)
    calll 3f
    movl %eax, 8(%edi)
    decl %ecx
    jnz 1b
    int $66
3:  movl 8(%edi), %eax
    addl $3, %eax
    addl (%esi), %eax
    retl
DONE call32
.code64
LOOP callptr
    leaq 3f(%rip), %rbx
1:  callq *%rbx
    decq %rcx
    jnz 1b
    int $66
3:  addq $1, (%rdi)
    movq 8(%rdi), %rax
    addq $3, %rax
    movq %rax, 8(%rdi)
    ret
DONE callptr
LOOP calllocal // 4-byte variables right below the return address
1:  call 3f
    decq %rcx
    jnz 1b
    int $66
3:  subq $24, %rsp
    movl $2, 20(%rsp)
    movl %ecx, 16(%rsp)
    addl $2, 20(%rsp)
    movl 20(%rsp), %eax
    addq %rax, (%rdi)
    addq $24, %rsp
    ret
DONE calllocal

// ---- The rest ----
LOOP twopages // the loop itself lies on two code pages
    jmp 1f
    .space 4096 - 17 - (. - _loop_twopages), 0x90
1:  addq $1, (%rdi)
    addq $2, 8(%rdi)
    movq 16(%rdi), %rax
    addq $3, %rax
    movq %rax, 16(%rdi)
    addq $4, (%rsi)
    decq %rcx
    jnz 1b
DONE twopages
LOOP carry
1:  addq (%rsi), %rax
    adcq 8(%rsi), %rdx
    movq %rax, (%rdi)
    movq %rdx, 8(%rdi)
    addb $3, 65(%rdi)
    addw $5, 130(%rdi)
    decq %rcx
    jnz 1b
DONE carry

LOOP othersslot
    xorl %r8d, %r8d
1:  movl 24(%rsp), %eax
    testl %r8d, %r8d
    je 3f
    movl %edi, 24(%rsp)
3:  addl $1, 32(%rsp)
    decq %rcx
    jne 1b
DONE othersslot
// One process of the fork test: each of rcx pages from rdi must hold rbx, then gets rsi. r8 and r10 count what was wrong before and after, r9 is what was there instead.
.p2align 12
.globl _fork_user, _fork_user_end
_fork_user:
    movabsq $0x1122334455667788, %r11 // each process has its own number here
1:  movq (%rdi), %rax
    cmpq %rbx, %rax
    je 2f
    incq %r8
    movq %rax, %r9
2:  movq %rsi, (%rdi)
    movq (%rdi), %rax
    cmpq %rsi, %rax
    je 3f
    incq %r10
3:  addq $4096, %rdi
    decq %rcx
    jnz 1b
    int $66
_fork_user_end:

// The writer raises the data and then the number at 64(%rdi). Who sees a number must see data at least as new. rbx counts the cases where not.
