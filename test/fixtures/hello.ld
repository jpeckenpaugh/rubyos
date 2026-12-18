ENTRY(_start)
SECTIONS
{
  . = 0x00010000;
  .text : { *(.text*) }
  .rodata : { *(.rodata*) }
  /DISCARD/ : { *(.ARM.*) *(.comment) *(.note*) *(.eh_frame*) }
}
