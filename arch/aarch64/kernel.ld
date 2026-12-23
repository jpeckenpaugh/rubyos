/* RubyOS AArch64 kernel image: QEMU virt loads the ELF at 0x40080000.
   The vector table is kept first and 2 KB aligned (VBAR_EL1). */
ENTRY(kernel_start)
SECTIONS {
  . = 0x40080000;
  /* VBAR_EL1 requires 2 KB alignment; boot entry is kernel_start in .text
     (ENTRY(_start) is not used here because musl crt1's _start is the user
     runtime entry that enter_user branches to; the two symbols collide). */
  . = ALIGN(2048);
  .vectors : { KEEP(*(.vectors)) }
  .text : {
    KEEP(*(.text.boot))
    KEEP(*(.init))
    *(.text .text.*)
    KEEP(*(.fini))
  }
  .rodata : { *(.rodata .rodata.*) *(.eh_frame*) *(.gcc_except_table*) }
  . = ALIGN(4096);
  .init_array : {
    PROVIDE_HIDDEN(__init_array_start = .);
    KEEP(*(SORT(.init_array.*)))
    KEEP(*(.init_array .ctors))
    PROVIDE_HIDDEN(__init_array_end = .);
  }
  .fini_array : {
    PROVIDE_HIDDEN(__fini_array_start = .);
    KEEP(*(.fini_array*))
    PROVIDE_HIDDEN(__fini_array_end = .);
  }
  . = ALIGN(64);
  __tdata_start = .;
  .tdata : { *(.tdata .tdata.*) }
  __tdata_end = __tdata_start + SIZEOF(.tdata);
  .tbss : { *(.tbss .tbss.*) *(.tcommon) }
  __tbss_end = ALIGN(__tdata_end, ALIGNOF(.tbss)) + SIZEOF(.tbss);
  .data : { *(.data.rel.ro*) *(.got*) *(.data .data.*) }
  . = ALIGN(4096);
  .bss (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(8);
    __bss_end = .;
  }
  _end = .;
  /DISCARD/ : { *(.note*) *(.comment) }
}
