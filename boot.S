/* Multiboot entry (32-bit) -> long mode -> kmain */
.section .multiboot,"a"
.align 4
/* flags: modules aligned, memory info, a video mode */
.long 0x1BADB002, 0x7, -(0x1BADB002+0x7)
.long 0, 0, 0, 0, 0         /* load addresses: unused, the ELF header has them */
/* the screen: a linear framebuffer, 1280x720, 32 bits a pixel. Under UEFI
   and on a PC GRUB takes the nearest mode the firmware has; QEMU's -kernel
   ignores the request and RubyOS sets the mode itself (lib/screen.rb). */
.long 0, 1280, 720, 32
.section .boot,"ax"
.code32
.globl start32
start32:
  cld
  mov $boot_stack_top, %esp
  mov %ebx, %esi              /* multiboot info */
  /* identity-map the first GB with 2 MB pages */
  movl $pdpt+3, pml4
  movl $pd+3, pdpt
  mov $pd, %edi
  mov $0x83, %eax
  mov $512, %ecx
1: mov %eax, (%edi)
  movl $0, 4(%edi)
  add $0x200000, %eax
  add $8, %edi
  loop 1b
  mov $pml4, %eax
  mov %eax, %cr3
  mov $0x620, %eax            /* PAE | OSFXSR | OSXMMEXCPT */
  mov %eax, %cr4
  mov $0xC0000080, %ecx       /* EFER: LME | SCE */
  rdmsr
  or $0x101, %eax
  wrmsr
  mov %cr0, %eax
  and $~4, %eax
  or $0x80000003, %eax        /* PG | MP | PE */
  mov %eax, %cr0
  lgdt gdtr
  ljmp $8, $long_mode
.code64
long_mode:
  mov $16, %ax
  mov %ax, %ds
  mov %ax, %es
  mov %ax, %ss
  mov $boot_stack_top, %rsp
  mov %esi, %edi
  call kmain
  hlt

/* SYSCALL lands here, still in ring 0. Switch stacks: the caller may be a
   leaf function with live data in its red zone. */
.text
.globl syscall_entry
syscall_entry:
  mov %rsp, saved_rsp(%rip)
  lea sys_stack_top(%rip), %rsp
  push %rcx; push %r11; push %rdi; push %rsi; push %rdx; push %r10; push %r8; push %r9
  mov %r10, %rcx              /* a4 */
  push %rax                   /* nr = 7th argument */
  call syscall_c
  add $8, %rsp
  pop %r9; pop %r8; pop %r10; pop %rdx; pop %rsi; pop %rdi; pop %r11; pop %rcx
  mov saved_rsp(%rip), %rsp
  push %r11
  popfq
  jmp *%rcx

.globl enter_user
enter_user: mov %rdi, %rsp
  xor %edx, %edx
  xor %ebp, %ebp
  jmp _start                  /* musl crt1 -> Spinel main */

.data
.align 8
.globl gdt
gdt: .quad 0, 0x00AF9A000000FFFF, 0x00CF92000000FFFF, 0, 0
gdtr: .word 39
  .quad gdt
.bss
.align 4096
.globl pml4
pml4: .skip 4096
pdpt: .skip 4096
pd: .skip 4096
saved_rsp: .skip 16
.skip 16384
.globl main_stack_top
boot_stack_top:
.skip 65536
sys_stack_top:
.align 16
.skip 8388608
main_stack_top:
