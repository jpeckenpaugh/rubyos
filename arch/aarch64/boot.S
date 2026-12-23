/* RubyOS AArch64 entry, early identity map, exception vectors, SVC stub.
   QEMU virt starts the ELF with x0 = DTB physical address. */

.equ FRAME_SIZE, 0x320          /* 31 GPRs + ELR/SPSR/SP_EL0 + pad + 32 Q regs */

/* Save x0..x30, ELR_EL1, SPSR_EL1, SP_EL0 and q0..q31 on the current
   (SP_EL1 exception) stack.  Frame layout matches struct trapframe in
   arch/aarch64/kernel.c. */
.macro SAVE_FRAME
    sub sp, sp, #FRAME_SIZE
    stp x0,  x1,  [sp, #0]
    stp x2,  x3,  [sp, #16]
    stp x4,  x5,  [sp, #32]
    stp x6,  x7,  [sp, #48]
    stp x8,  x9,  [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30,      [sp, #240]
    mrs x0, elr_el1
    str x0, [sp, #248]
    mrs x0, spsr_el1
    str x0, [sp, #256]
    mrs x0, sp_el0
    str x0, [sp, #264]
    stp q0,  q1,  [sp, #288]
    stp q2,  q3,  [sp, #320]
    stp q4,  q5,  [sp, #352]
    stp q6,  q7,  [sp, #384]
    stp q8,  q9,  [sp, #416]
    stp q10, q11, [sp, #448]
    stp q12, q13, [sp, #480]
    stp q14, q15, [sp, #512]
    stp q16, q17, [sp, #544]
    stp q18, q19, [sp, #576]
    stp q20, q21, [sp, #608]
    stp q22, q23, [sp, #640]
    stp q24, q25, [sp, #672]
    stp q26, q27, [sp, #704]
    stp q28, q29, [sp, #736]
    stp q30, q31, [sp, #768]
.endm

.macro RESTORE_FRAME
    ldr x0, [sp, #248]
    msr elr_el1, x0
    ldr x0, [sp, #256]
    msr spsr_el1, x0
    ldr x0, [sp, #264]
    msr sp_el0, x0
    ldp q0,  q1,  [sp, #288]
    ldp q2,  q3,  [sp, #320]
    ldp q4,  q5,  [sp, #352]
    ldp q6,  q7,  [sp, #384]
    ldp q8,  q9,  [sp, #416]
    ldp q10, q11, [sp, #448]
    ldp q12, q13, [sp, #480]
    ldp q14, q15, [sp, #512]
    ldp q16, q17, [sp, #544]
    ldp q18, q19, [sp, #576]
    ldp q20, q21, [sp, #608]
    ldp q22, q23, [sp, #640]
    ldp q24, q25, [sp, #672]
    ldp q26, q27, [sp, #704]
    ldp q28, q29, [sp, #736]
    ldp q30, q31, [sp, #768]
    ldp x0,  x1,  [sp, #0]
    ldp x2,  x3,  [sp, #16]
    ldp x4,  x5,  [sp, #32]
    ldp x6,  x7,  [sp, #48]
    ldp x8,  x9,  [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30,      [sp, #240]
    add sp, sp, #FRAME_SIZE
.endm

.macro VENTRY target
    .balign 128
    b \target
.endm

/* Vector stubs.  Normal code runs at EL1 with SPSel=0 (SP_EL0 task stacks);
   exceptions switch to SP_EL1.  SVC is dispatched to syscall_entry. */
.macro SYNC_VEC name, swin, swout
    .globl \name
\name:
    .if \swin
    msr spsel, #1
    .endif
    SAVE_FRAME
    mrs x0, esr_el1
    lsr x0, x0, #26
    cmp x0, #0x15               /* EC = SVC from AArch64 */
    b.ne 1f
    mov x0, sp
    bl syscall_entry
    b 2f
1:
    mov x0, sp
    bl sync_handler
2:
    RESTORE_FRAME
    .if \swout
    msr spsel, #0
    .endif
    eret
.endm

.macro IRQ_VEC name, swin, swout
    .globl \name
\name:
    .if \swin
    msr spsel, #1
    .endif
    SAVE_FRAME
    mov x0, sp
    bl irq_handler
    RESTORE_FRAME
    .if \swout
    msr spsel, #0
    .endif
    eret
.endm

.macro FATAL_VEC name, swin, swout, handler
    .globl \name
\name:
    .if \swin
    msr spsel, #1
    .endif
    SAVE_FRAME
    mov x0, sp
    bl \handler
    b .
.endm

.section .vectors, "ax", %progbits
.balign 2048
.globl vectors
vectors:
    VENTRY sync_entry           /* Current EL with SP0: sync */
    VENTRY irq_entry            /* Current EL with SP0: IRQ */
    VENTRY fiq_entry            /* Current EL with SP0: FIQ */
    VENTRY serror_entry         /* Current EL with SP0: SError */
    VENTRY vec_spx_sync         /* Current EL with SPx: sync */
    VENTRY vec_spx_irq
    VENTRY vec_spx_fiq
    VENTRY vec_spx_serr
    VENTRY vec_el0_sync         /* Lower EL AArch64 */
    VENTRY vec_el0_irq
    VENTRY vec_el0_fiq
    VENTRY vec_el0_serr
    VENTRY vec_a32_sync         /* Lower EL AArch32 */
    VENTRY vec_a32_irq
    VENTRY vec_a32_fiq
    VENTRY vec_a32_serr
    .balign 2048

.section .text.boot, "ax", %progbits
.globl kernel_start
kernel_start:
    msr daifset, #0xf
    mov x19, x0                 /* preserve DTB pointer across EL drops */

    mrs x0, CurrentEL
    lsr x0, x0, #2
    cmp x0, #3
    b.eq el3_entry
    cmp x0, #2
    b.eq el2_entry
    b el1_entry

el3_entry:
    /* Drop from EL3 to EL2 (non-secure, AArch64). */
    mrs x0, scr_el3
    orr x0, x0, #(1 << 10)      /* RW */
    orr x0, x0, #(1 << 8)       /* HCE */
    orr x0, x0, #(1 << 0)       /* NS */
    msr scr_el3, x0
    msr cptr_el3, xzr
    mov x0, #0x3c9              /* EL2h, DAIF masked */
    msr spsr_el3, x0
    ldr x0, =el2_entry
    msr elr_el3, x0
    isb
    eret

el2_entry:
    /* Drop from EL2 to EL1 and allow the generic timer / FP/SIMD. */
    mrs x0, hcr_el2
    mov x1, #0x80000000         /* RW=1 */
    orr x0, x0, x1
    orr x0, x0, #(1 << 8)       /* HCE: PSCI HVC calls from EL1 */
    msr hcr_el2, x0
    mov x0, #3                  /* EL1PCTEN | EL1PCEN */
    msr cnthctl_el2, x0
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr           /* no FP/SIMD traps */
    mov x0, #0x3c5              /* EL1h, DAIF masked */
    msr spsr_el2, x0
    ldr x0, =el1_entry
    msr elr_el2, x0
    isb
    eret

el1_entry:
    /* Zero __bss_start..__bss_end before using stacks/page tables. */
    ldr x1, =__bss_start
    ldr x2, =__bss_end
1:  cmp x1, x2
    b.hs 2f
    str xzr, [x1], #8
    b 1b
2:
    /* SP_EL1 is the exception stack; SP_EL0 is the current task stack. */
    msr spsel, #1
    ldr x0, =exc_stack_top
    mov sp, x0
    msr spsel, #0
    ldr x0, =boot_stack_top
    mov sp, x0

    /* Early identity map:
       L0[0] -> L1 table
       L1[0]  0x00000000..0x3fffffff Device-nGnRnE (GIC, PL011, ...)
       L1[1..3] 0x40000000..0xffffffff Normal write-back RAM */
    ldr x0, =pml4
    ldr x1, =l1_table
    add x2, x1, #3              /* table descriptor valid */
    str x2, [x0]
    mov x2, #0x405              /* valid block, AF, AttrIndx=1 Device */
    str x2, [x1, #0]
    ldr x2, =0x40000701         /* Normal WB inner-shareable block */
    str x2, [x1, #8]
    ldr x2, =0x80000701
    str x2, [x1, #16]
    ldr x2, =0xc0000701
    str x2, [x1, #24]
    dsb sy

    /* MAIR: Attr0 Normal WB 0xff, Attr1 Device-nGnRnE 0x00,
       Attr2 Normal non-cacheable 0x44. */
    ldr x0, =0x00000000004400ff
    msr mair_el1, x0
    /* TCR_EL1: T0SZ=16 (48-bit), IRGN0=WBWA, ORGN0=WBWA, SH0=inner,
       TG0=4KB, EPD1=1, IPS=40-bit. */
    ldr x0, =0x0000000200803510
    msr tcr_el1, x0
    ldr x0, =pml4
    msr ttbr0_el1, x0
    dsb sy
    isb
    tlbi vmalle1
    dsb sy
    isb
    ic iallu
    dsb sy
    isb

    /* Enable MMU, D-cache and I-cache; leave alignment checks off. */
    mrs x0, sctlr_el1
    bic x0, x0, #(1 << 1)       /* A */
    bic x0, x0, #(1 << 3)       /* SA */
    bic x0, x0, #(1 << 4)       /* SA0 */
    bic x0, x0, #(1 << 25)      /* EE: little endian */
    orr x0, x0, #(1 << 0)       /* M */
    orr x0, x0, #(1 << 2)       /* C */
    orr x0, x0, #(1 << 12)      /* I */
    msr sctlr_el1, x0
    isb

    /* Enable FP/SIMD for EL1/EL0. */
    mrs x0, cpacr_el1
    orr x0, x0, #(3 << 20)
    msr cpacr_el1, x0
    isb

    ldr x0, =vectors
    msr vbar_el1, x0
    isb

    mov x0, x19                 /* DTB back into first argument */
    bl kmain
1:  wfi
    b 1b
    .ltorg

.text
.balign 4
SYNC_VEC sync_entry, 1, 1       /* Current EL SP0 */
IRQ_VEC  irq_entry,  1, 1
FATAL_VEC fiq_entry, 1, 1, fiq_handler
FATAL_VEC serror_entry, 1, 1, serror_handler

SYNC_VEC vec_spx_sync, 0, 0     /* Current EL SPx */
IRQ_VEC  vec_spx_irq,  0, 0
FATAL_VEC vec_spx_fiq, 0, 0, fiq_handler
FATAL_VEC vec_spx_serr, 0, 0, serror_handler

SYNC_VEC vec_el0_sync, 1, 1     /* Lower EL AArch64 */
IRQ_VEC  vec_el0_irq,  1, 1
FATAL_VEC vec_el0_fiq, 1, 1, fiq_handler
FATAL_VEC vec_el0_serr, 1, 1, serror_handler

SYNC_VEC vec_a32_sync, 1, 1     /* Lower EL AArch32 */
IRQ_VEC  vec_a32_irq,  1, 1
FATAL_VEC vec_a32_fiq, 1, 1, fiq_handler
FATAL_VEC vec_a32_serr, 1, 1, serror_handler

/* SVC entry: x0 = struct trapframe*.  Calls
   syscall_c(x0..x5, x8), stores the result in saved x0 and makes sure the
   saved ELR is past the SVC instruction. */
.globl syscall_entry
.balign 4
syscall_entry:
    stp x29, x30, [sp, #-32]!
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #0]
    ldr x1, [x19, #8]
    ldr x2, [x19, #16]
    ldr x3, [x19, #24]
    ldr x4, [x19, #32]
    ldr x5, [x19, #40]
    ldr x6, [x19, #64]          /* saved x8: syscall number */
    bl syscall_c
    str x0, [x19, #0]           /* return value into saved x0 */
    ldr x1, [x19, #248]         /* ELR_EL1 */
    ldr w2, [x1]
    lsr w2, w2, #24
    cmp w2, #0xd4               /* ELR at SVC itself? advance by 4 */
    b.ne 1f
    add x1, x1, #4
    str x1, [x19, #248]
1:
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

/* Called from kmain: enter_user(sp) switches to the initial musl stack and
   branches to musl _start. */
.globl enter_user
.balign 4
enter_user:
    msr spsel, #0
    mov sp, x0                  /* SP_EL0 task stack */
    mov x0, xzr
    mov x1, xzr
    mov x29, xzr
    mov x30, xzr
    b _start

.section .bss, "aw", %nobits
.balign 4096
.globl pml4
pml4:
    .skip 4096
.balign 4096
.globl l1_table
l1_table:
    .skip 4096

.balign 16
exc_stack_bottom:
    .skip 65536
.globl exc_stack_top
exc_stack_top:

.balign 16
boot_stack_bottom:
    .skip 65536
.globl boot_stack_top
boot_stack_top:

.balign 16
main_stack_bottom:
    .skip 8388608
.globl main_stack_top
main_stack_top:
