# RubyOS AArch64 Port Audit and Engineering Plan

Goal: boot RubyOS headlessly on QEMU `virt` (AArch64), with PL011 serial output/input,
the ARM Generic Timer driving the 100 Hz tick/scheduler, and Fluxpinel `irb` over serial.
The existing x86_64 multiboot path (`boot.S`, `kernel.c`, `kernel.ld`, `build.sh`, `run.sh`)
stays the default and is not modified by this first porting work.

Scope of this document: audit only; no x86_64 files have been changed.

---

## 1. x86-64-specific dependencies in the current tree

### `boot.S`

- Multiboot 1 header (`.multiboot`, magic `0x1BADB002`, memory/video flags, 1280x720x32
  framebuffer request); entered by GRUB in 32-bit protected mode.
- 32-bit entry `start32`, 2 MB identity mapping of the first 1 GB in `pml4`/`pdpt`/`pd`,
  PAE (`CR4.PAE`), long mode (`EFER.LME|SCE`, `CR0.PG|MP|PE`), `lgdt`, far jump to
  64-bit `long_mode`, call `kmain` with Multiboot info in `%edi`.
- GDT with x86 code/data/64-bit descriptors and TSS slot (`gdt`, `gdtr`).
- `syscall_entry`: x86 `SYSCALL` entry, switches to `sys_stack_top`, pushes
  rcx/r11/rdi/rsi/rdx/r10/r8/r9, moves `r10` to 4th argument, calls `syscall_c`,
  restores registers and returns via `jmp *%rcx` with `popfq`.
- `enter_user`: sets `%rsp` to the musl initial stack, clears `%edx`/`%ebp`, jumps to musl `_start`.
- BSS page tables (`pml4`, `pdpt`, `pd`), `saved_rsp`, boot/syscall/main stacks
  (`boot_stack_top`, `sys_stack_top`, `main_stack_top`).

### `kernel.c`

- Port I/O inline assembly: `outb`, `inb`, `outw`, `inw`, `outl`, `inl`; MSR access
  `wrmsr`/`rdmsr`; COM1 serial at `0x3F8`/`0x3FD`; `halt()` uses `cli;hlt`.
- x86 4-level paging: `pml4` symbol, `entry`/`pte`, PTE present/write bits, 2 MB
  huge-page `PS` bit, software `LARGE=0x80`, `GUARD=0x200`, `invlpg`, CR3 reload in
  `unreach()`, PAT MSR `0x277` for write-combining screen.
- Exception/interrupt model: `__attribute__((interrupt))` handlers, x86 `iframe`
  layout, `mov %cr2`, IDT gates, TSS/IST stacks, `lidt`/`ltr`, PIC/PIT/PS/2/APIC
  setup, x2APIC MSRs. Vector assignments: timer 32, keyboard 33, mouse 44,
  APIC timer 48, spurious 39/47/255.
- `kmain`: COM1 init, Multiboot info parsing, PAT/MSR setup, TSS/GDT/IDT setup,
  `syscall` MSRs (`STAR` `0xC0000081`, `LSTAR` `0xC0000082`, `FMASK` `0xC0000084`),
  construction of the musl `execve` initial stack and `PT_TLS` program header,
  then `enter_user`.
- Multiboot-dependent boot info: `reach`/`unreach` (early page tables below 4 GB),
  `keep_boot_info`, `read_boot_info`, `boot_cmdline`, `boot_mmap`, `boot_fb`,
  `hw_multiboot`. Framebuffer addresses/pitch/RGB bit positions come from GRUB.
- Linux x86-64 syscall assumptions, especially `SYS_arch_prctl` setting `FS` MSR
  `0xC0000100`, x86 syscall numbers, and `SYS_*` names that do not exist on AArch64
  (see §2).
- Hardware exports and constants: `VBASE=0x10000000000`, `PAGE=4096`, `GUARD=0x200`,
  `ioctl` `TIOCGWINSZ=0x5413`; `hw_*` functions listed in §2.
- Compile assumptions: `-mgeneral-regs-only`, `-fcf-protection=none` (build), x86
  inline asm, x86 `struct iframe`, x86 page-table descriptor bits.

### `kernel.ld`

- `ENTRY(start32)` and load address `0x200000` tied to Multiboot/GRUB loading.
- `.multiboot` and `.boot` sections kept first; `.init_array`/`.fini_array`;
  TLS symbols `__tdata_start`, `__tdata_end`, `__tbss_end` needed by musl's static
  TLS initialization; normal `.data`/`.bss`, `_end`; discard notes/comments.
- No AArch64 vector-table alignment/section (`.vectors`, 2 KB aligned), no ELF64
  AArch64 physical load address convention.

### `build.sh` and x86 launch/build support

- `CC=x86_64-linux-musl-gcc`; `build/` is x86-specific output (including `rt.a`).
- Compiles Spinel runtime and Prism with the x86_64 cross compiler, then runs host
  Spinel to generate `kernel_rb.c`; runs `entry_gen.rb`, `ivar_gen.rb`, X-ray
  (`tools/xray.rb x86-64 ...`), and compiles `xray_data.c`/`graph_map.c`.
- `kernel.c` flags include x86-only `-fcf-protection=none`; `boot.S` is assembled by
  the x86 compiler; links with `kernel.ld`; `objcopy -O elf32-i386` makes the 32-bit
  Multiboot container QEMU `-kernel` expects.
- `run.sh`, `tools/qemu-pc.sh`, `tools/make-iso.sh`, `Dockerfile`, and tests assume
  `qemu-system-x86_64`, IDE/AC97/RTL8139, `-vga std`, VNC, and x86 firmware.
- Host-side Spinel/Fluxpinel already has AArch64 support in its runtime
  (`vendor/spinel/lib/sp_fiber.c`, `sp_fiber_ctx.h` include an AArch64 cooperative
  context switch), so the main porting boundary is the kernel, ABI glue, and drivers.

---

## 2. Syscalls and hardware primitives: AArch64/QEMU `virt` mapping

### 2.1 Syscalls in `kernel.c`

On AArch64 musl uses the Linux AArch64 ABI: syscall number in `x8`, arguments in
`x0`-`x5`, `svc #0`, result in `x0`, with `SYS_*` values from the target
`<sys/syscall.h>`. The existing `syscall_c(a,b,c,d,e,f,nr)` can remain, but the
exception/SVC stub must pass `x0..x5` and `x8` into it and write the result back to
the saved `x0`. `ELR_EL1` must be advanced past the `svc` instruction (4 bytes) on
return. AArch64 needs `VBAR_EL1` vector handling instead of `syscall_entry`, and
`SYS_*` cases that only exist on x86 must be guarded with `#ifdef` so the file
compiles with the AArch64 musl headers.

| `kernel.c` case | Current behavior | AArch64 action / note |
|---|---|---|
| `SYS_write` / `SYS_writev` | fd 2 -> serial; fd 1 -> stdout ring | Same; serial goes through PL011 on AArch64. AArch64 numbers are used via `SYS_*` macros. |
| `SYS_mmap` | anonymous private mappings at `VBASE`; `MAP_FIXED`/`MAP_ANONYMOUS` checks (`d&0x10`, `d&0x20` fd check) | Same flag values on AArch64 (`MAP_FIXED=0x10`, `MAP_ANONYMOUS=0x20`); use the 48-bit 4-level AArch64 page tables. |
| `SYS_munmap` / `SYS_madvise` | `release` pages; `MADV_DONTNEED==4` | Same semantics; replace `invlpg` with AArch64 TLB maintenance. |
| `SYS_brk` | returns 0 (musl uses mmap) | Same. |
| `SYS_arch_prctl` | x86 TLS FS base MSR | **Does not exist on AArch64**; guard with `#ifdef SYS_arch_prctl`. AArch64 musl sets TLS through `TPIDR_EL0` directly (`msr tpidr_el0`), so no kernel syscall is needed. |
| `SYS_clock_gettime` | 100 Hz tick -> seconds/nsec | Same tick-based result initially; can improve using `CNTPCT_EL0`/`CNTFRQ_EL0` later. |
| `SYS_prlimit64` | reports 8 MB stack limits | Same; also needed for Spinel stack-overflow logic. |
| `SYS_rt_sigaction` | records SIGSEGV/SIGALRM handler pointers from first word | Verify AArch64 musl kernel `sigaction` layout; handler remains a direct callable pointer. Signal numbers `SIGSEGV=11`, `SIGALRM=14` are unchanged on Linux/AArch64. |
| `SYS_mprotect` | guard pages / `protect` | Same intent; AArch64 data-abort permission/translation fault checks instead of `#PF`. |
| `SYS_sigaltstack` | records `ss_sp+ss_size` for SIGSEGV delivery | Same structure fields (`ss_sp`, `ss_flags`, `ss_size`); use alt stack when delivering `deliver_segv`. |
| `SYS_mremap` | returns `-ENOMEM` (musl copies) | Same. |
| `SYS_rt_sigprocmask` | no-op returns 0 | Same (kernel delivers alarm/SEGV directly without actual signal masks). |
| `SYS_set_tid_address`, `SYS_gettid`, `SYS_getpid` | return 1 | Same; all exist on AArch64. |
| `SYS_ioctl` | returns 25x80 `TIOCGWINSZ` for fd 1/2 | `TIOCGWINSZ=0x5413` is also the asm-generic/AArch64 value; keep or adapt to headless serial size. |
| `SYS_open` / `SYS_openat` | only `/dev/null` opens as fd 3 | **`SYS_open` is absent on AArch64**; guard it and rely on `SYS_openat`. |
| `SYS_stat`, `SYS_lstat`, `SYS_newfstatat`, `SYS_access`, `SYS_readlink` | return `-ENOENT` | **`SYS_stat`, `SYS_lstat`, `SYS_access`, `SYS_readlink` are absent on AArch64**; guard/remove those labels and handle `SYS_newfstatat` (plus `SYS_faccessat`/`SYS_readlinkat` if musl emits them). |
| `SYS_getcwd` | returns `"/"` | Same. |
| `SYS_read`, `SYS_readv`, `SYS_close` | return 0 | Same; add serial input for headless console separately rather than pretending stdin is a file. |
| `SYS_fstat`, `SYS_fcntl`, `SYS_pipe` | return `-EBADF`/`-ENOSYS` | **`SYS_pipe` is absent on AArch64**; guard it and add `SYS_pipe2` if needed. |
| `SYS_getuid`, `SYS_geteuid`, `SYS_getgid`, `SYS_getegid` | return 0 | Same; exist on AArch64. |
| `SYS_exit`, `SYS_exit_group` | drain stdout, print exit message, halt | Same; halt via `wfi` loop. |

Not currently handled and expected to return `-ENOSYS`: `futex`, `getrandom`, `uname`,
etc. Single-threaded Spinel/Fluxpinel should not require threads/futex; revisit only
if an irb program calls one.

### 2.2 `lib/hw.rb` primitives and AArch64 equivalents

| FFI primitive(s) | x86-64 role | AArch64/QEMU `virt` equivalent |
|---|---|---|
| `hw_outb`, `hw_inb`, `hw_outw`, `hw_inw`, `hw_outl`, `hw_inl` | Port I/O for COM1, PIC, PIT, PS/2, CMOS, PCI config, Bochs VBE | No port-I/O address space on AArch64. Keep as safe stubs: out = no-op, in = `0xFF`/`0xFFFF`/`0xFFFFFFFF` so PC probes report absent. Add PL011/serial primitives for output and input. If PCI is added later, use ECAM MMIO (`0x3f000000` on QEMU virt) instead of `0xCF8/0xCFC`. |
| `hw_poke8/16/32/64`, `hw_peek8/16/32` | Direct memory/MMIO access | Same volatile accesses on identity-mapped MMIO/RAM; insert `dsb`/`isb` ordering where device registers require it. |
| `hw_sti` | x86 `sti` | `msr daifclr, #2; isb` (unmask IRQ only). |
| `hw_hlt` | `cli;hlt` idle | `dsb sy; wfi` (keep IRQ enabled; scheduler wakes on timer). |
| `hw_ticks` | PIT/APIC counter incremented by timer IRQ | Increment in ARM Generic Timer IRQ handler (100 Hz); return the same `ticks`. |
| `hw_key`, `hw_mouse` | PS/2 IRQ byte queues | No PS/2 on QEMU `virt`; return `-1`. Headless serial input/console should use new PL011 read primitives, not PS/2 queues. |
| `hw_map(phys,len)` | 2 MB identity map for device BARs, refusing >= `VBASE` | Identity-map physical range as Device memory through AArch64 page tables (or return `phys` if already mapped in the boot identity map); keep `phys+len <= VBASE` guard. Use AArch64 TLB invalidation. |
| `hw_map_screen(phys,len)` | PAT write-combining framebuffer mapping | No PAT. Map as Normal memory (write-back or non-cacheable) or fail/return `0` in headless mode; framebuffer path is optional for milestone 1. |
| `hw_boot_info(n)` | GRUB Multiboot framebuffer fields | Parse an optional DTB framebuffer (`simple-framebuffer`) or return all zeros when headless; zeros make `Screen` fall back to `draw_unseen`. |
| `hw_viewport_width`, `hw_viewport_height` | 1280x720 virtual desktop size | Keep constants for compatibility, or report headless console dimensions; headless mode should not depend on them. |
| `hw_dma(len)` | 16 MB contiguous zeroed identity-mapped DMA pool | Same implementation on identity-mapped RAM; add cache maintenance (`dc cvac`/`dc ivac` + `dsb`) around non-coherent device DMA when virtio devices are added later. |
| `hw_stdout` | stdout byte ring drained by `WM#drain_stdout` | Same ring; add a headless consumer that drains it to PL011 serial (or route `RubyOS.stdout_sink`). |
| `hw_stat(w)` | memory total/used/pieces/faults | Same implementation; memory ranges come from DTB instead of Multiboot. |
| `hw_rdmsr`, `hw_wrmsr` | x86 MSRs (APIC, PAT, FS) | No MSR file. Return 0/no-op so `LocalApic.present?` is false and legacy calls are harmless; expose ARM system-register helpers instead of pretending MSRs exist. |
| `hw_multiboot` | copied Multiboot info/command line | Return 0 (or a clearly separate synthetic boot-info block). Add `hw_bootargs`/DTB derived command-line access instead of relying on Multiboot layout. |

New primitives recommended for the AArch64 port (added to both C kernels and
`lib/hw.rb`):

- `hw_arch()` -> `0` x86_64, `1` aarch64, `2` wasm (or expose a Ruby constant
  generated by the build) so Ruby can branch without probing ports.
- `hw_serial_putc(c)`, `hw_serial_ready()`, `hw_serial_getc()` (PL011-backed; x86
  implementation can remain COM1 for compatibility).
- `hw_timer_start(hz)`, `hw_timer_count()`/`hw_ticks`, optional `hw_gic_init()`;
  GIC/timer register programming belongs in `arch/aarch64/kernel.c` because
  `CNTP_*`/`ICC_*` are system registers/Ruby cannot access them via `hw_peek`.
- `hw_reboot()` (PSCI `SYSTEM_RESET` via HVC/SMC on QEMU `virt`; x86 keeps port
  `0x64`/`0xCF9`).
- `hw_bootargs()`/`hw_fdt()` for DTB boot command line/debug info.

### 2.3 QEMU `virt` platform map and device plan

Use `-machine virt,gic-version=2,cpu=cortex-a53` as the deterministic first target;
support GICv3 detection from the DTB later (or immediately via the same GIC
abstraction). QEMU `virt` has no legacy x86 devices: no PIC/PIT/APIC/CMOS/PS-2/
Bochs-VGA/PCI-config ports, no ACPI tables.

- **RAM / DTB**: RAM base `0x40000000`, size supplied by `-m` (e.g. 512 MB ->
  `0x40000000..0x60000000`); parse `/memory` `reg` from the DTB passed in `x0`.
  QEMU places the DTB in RAM; reserve `[dtb, dtb + totalsize)` in the frame
  allocator before handing out pages (and copy `/chosen` bootargs early).
- **MMIO / identity map**: map the low device window (`0x00000000..0x3fffffff`) as
  Device-nGnRnE and RAM as Normal write-back in early page tables. Key addresses:
  GIC distributor `0x08000000`; GICv2 CPU interface `0x08010000`; GICv3
  redistributor `0x080A0000` (distributor at `0x08000000`); PL011 UART0
  `0x09000000`; PL031 RTC `0x09010000`; virtio-mmio window around `0x0a000000`.
  USB/PCIe/network/disk are later milestones.
- **DTB parser**: a small big-endian FDT reader in `arch/aarch64/kernel.c`
  (header magic `0xd00dfeed`, `totalsize`, `off_dt_struct`, `off_dt_strings`,
  `off_mem_rsvmap`; nodes/properties with `#address-cells`/`#size-cells`) reading:
  `/memory`, `/chosen` (`bootargs`, `stdout-path`), `/aliases`, `/cpus`, timer
  (`arm,armv8-timer` interrupts: secure phys PPI 13, non-secure phys PPI 14,
  virtual PPI 11, hyp PPI 10), GIC (`arm,gic-2` or `arm,gic-v3` reg), and optional
  `simple-framebuffer`. No libfdt dependency is needed.
- **PL011 UART**: base `0x09000000`, registers DR `+0x00`, FR `+0x18`
  (`TXFF=1<<5`, `RXFE=1<<4`, `BUSY=1<<3`), IBRD `+0x24`, FBRD `+0x28`, LCR_H `+0x2C`,
  CR `+0x30` (`UARTEN|TXE|RXE = 0x301`), IMSC `+0x38`, ICR `+0x44`. Initialize
  8N1/FIFO; transmit by waiting for `!TXFF` then writing DR. Receive by polling
  `FR.RXFE` (simplest for first scheduler milestone) or enable RXIM + GIC SPI 1
  (INTID 33) later. QEMU `-serial stdio`/`-nographic` connects this UART.
- **ARM Generic Timer**: read `CNTFRQ_EL0` (typically 62.5 MHz on QEMU `virt`) and
  use the non-secure physical timer `CNTP_TVAL_EL0`/`CNTP_CTL_EL0` (or `CNTP_CVAL_EL0`)
  to generate 100 Hz ticks. PPI 14 maps to GIC INTID `16+14=30`. Timer IRQ:
  reload/advance comparator, increment `ticks`, call `alarm_handler(14)` (SIGALRM
  semantics used by Fluxpinel `STOP_TRAP`/`Scheduler#preempt`). If booting at EL2,
  set `CNTHCTL_EL2.EL1PCTEN/EL1PCEN` and clear `CNTVOFF_EL2`.
- **GICv2**: distributor enable `GICD_CTLR=1`; CPU interface enable `GICC_CTLR=1`,
  priority mask `GICC_PMR=0xFF`; enable timer INTID 30 (PPI bank `GICD_ISENABLER0`
  bit 30) and optional UART INTID 33 (SPI bank `GICD_ISENABLER1` bit 1). IRQ
  handler reads `GICC_IAR` (+0x0C), dispatches timer/UART, writes `GICC_EOIR`
  (+0x10); ignore spurious IDs >= 1020.
- **GICv3** (later/detectable): distributor `0x08000000`, redistributor per CPU
  `0x080A0000` (RD base + SGI base +0x10000); clear `GICR_WAKER.ProcessorSleep` and
  wait for `ChildrenAsleep`; set `GICR_IGROUPR0`, enable PPI 30 in
  `GICR_ISENABLER0` and SPI 33 in `GICD_ISENABLER1`; enable system-register CPU
  interface via `ICC_SRE_EL1`/`ICC_SRE_EL2`, `ICC_PMR_EL1=0xFF`, `ICC_IGRPEN1_EL1=1`;
  acknowledge/EOI with `ICC_IAR1_EL1`/`ICC_EOIR1_EL1`.
- **PL031 RTC** (optional `Clock` support): `0x09010000`, read seconds-since-epoch
  at `RTCDR` `+0x00`; replace/guard CMOS port access in `lib/rtc.rb`.

### 2.4 AArch64 kernel mechanics that replace x86 boot/exception code

- **Boot protocol**: QEMU loads the ELF entry at `_start` with `x0` = DTB physical
  address (and secondary CPUs held off; `-smp 1` for milestone 1). Mask DAIF,
  inspect `CurrentEL`; if at EL2 set `HCR_EL2.RW=1`, `CNTHCTL_EL2`, clear
  `CNTVOFF_EL2`, configure `CPTR_EL2`, then `eret` to EL1; if at EL3 either drop
  similarly or assert/panic. Enable FP/SIMD at EL1 (`CPACR_EL1.FPEN=0b11`) because
  Spinel/Fluxpinel use floating point/NEON; mask interrupts until GIC/timer are
  ready.
- **MMU/paging**: 4 KB granule, 48-bit VA (4 levels L0-L3, same 39/30/21/12 walk
  shifts as x86 PML4, required because `VBASE=1TB=1<<40` exceeds 39-bit VA).
  `TCR_EL1` with `T0SZ=16`, TTBR0 only (`EPD1=1`), `MAIR_EL1` attributes for
  Normal WB (Attr0) and Device-nGnRnE (Attr1), optional Normal non-cacheable
  (Attr2) for screens. Set AF on descriptors; blocks at L1 (1 GB) / L2 (2 MB) for
  early MMIO/RAM identity maps, pages at L3 for demand-paged heap/guard pages.
  TLB maintenance with `dsb ishst; tlbi vae1is, va>>12; dsb ish; isb` (or
  `tlbi vmalle1is`) instead of `invlpg`/CR3 reload. Guard pages use an invalid
  descriptor with a software marker; SIGSEGV delivery checks ESR/FAR/ELR/SPSR.
- **Exceptions/IRQs**: replace IDT/TSS/IST/`__attribute__((interrupt))` with a
  2 KB-aligned `VBAR_EL1` vector table (sync/IRQ/FIQ/SError for current-EL SP0,
  current-EL SPx, lower-EL AArch64/AArch32) and assembly stubs that save/restore
  x0-x30, SP_EL0, ELR_EL1, SPSR_EL1, and FP/SIMD state if kernel C may call
  libc/NEON. Run task/fiber stacks on SP_EL0 and use SP_EL1 as the exception
  stack (or explicitly switch stacks in stubs) so faults/IRQs do not overflow the
  interrupted stack. Handle SVC via `ESR_EL1.EC=0x15` and advance `ELR_EL1 += 4`;
  handle data aborts via `FAR_EL1`/`ESR_EL1` (translation fault -> demand page if
  VA in `[VBASE,vnext)`; guard marker -> call `segv_handler` on `alt_sp`; otherwise
  panic with FAR/ELR/ESR). `hw_sti`/`hw_hlt` map to `daifclr/wfi`.
- **Memory allocation**: same frame allocator/demand paging, but RAM ranges come
  from DTB `/memory`; reserve kernel image (`_start.._end`), DTB, boot stacks, and
  any framebuffer. `VBASE` remains 1 TB; physical addresses are identity-mapped.
- **User/runtime entry**: keep the musl initial-stack `argc/argv/envp/auxv` layout
  including the single `PT_TLS` phdr (ELF64 Phdr layout is identical on AArch64);
  `enter_user` sets SP to that stack, clears x29/x30 (and x0 as appropriate), and
  branches to musl `_start`. musl's AArch64 startup sets `TPIDR_EL0` itself.

---

## 3. Files to create (without touching x86_64 files)

```text
arch/aarch64/boot.S          AArch64 entry, EL2->EL1 drop, early identity page
                             tables, VBAR_EL1 vector table and save/restore stubs,
                             SVC/IRQ/abort trampolines, enter_user, halt, stacks
arch/aarch64/kernel.c        AArch64 port of the kernel: DTB parser, PL011,
                             Generic Timer, GICv2 (and v3 later), AArch64 page
                             tables/demand paging/guard faults, SVC syscall
                             dispatch, all hw_* exports, boot info/command line
arch/aarch64/kernel.ld       ENTRY(_start), load at 0x40080000 (QEMU virt RAM),
                             2 KB-aligned .vectors first, .text/.rodata,
                             init_array/fini_array, tdata/tbss TLS symbols,
                             .data/.bss, _end; no .multiboot
build-aarch64.sh             Separate build-aarch64/ output; aarch64-linux-musl-gcc
                             for Spinel runtime + Prism + kernel + boot.S; host
                             Spinel generation; xray target "aarch64"; ELF64 link
                             (no objcopy -O elf32-i386); cross nm for xray sizes
run-aarch64.sh               qemu-system-aarch64 -M virt,gic-version=2
                             -cpu cortex-a53 -m 512 -smp 1 -display none
                             -serial stdio -monitor none -no-reboot
                             -kernel build-aarch64/rubyos64.elf
                             (RUBYOS_SERIAL/optional headless args)
```

Optional supporting files (may be added later without touching x86 behavior):

```text
arch/aarch64/README.md       Toolchain/QEMU prerequisites and debug notes
lib/headless.rb              Serial console/IRB task for headless AArch64:
                             PL011 line input, Fluxpinel.session, IrbLine/
                             Program tasks, serial output draining
```

The first port can duplicate/adapt common kernel logic in `arch/aarch64/kernel.c`
and keep root `kernel.c` untouched; once the AArch64 path is stable, shared
syscall/frame-allocator code can be factored into arch-neutral headers. Do not reuse
`build/` (its `rt.a` is x86_64) or the x86 `objcopy`/Multiboot steps. Cross-compiling
the Spinel runtime with the AArch64 musl compiler is required; Spinel's generated C
and host compiler passes are target-neutral. `tools/xray.rb` accepts an arbitrary
target label, so use `aarch64` for its sizes metadata.

---

## 4. Ruby files needing architecture guards/stubs

### `lib/hw.rb`

- Add FFI declarations for the new arch/serial/timer/bootargs/reboot primitives.
- `Serial.log`: currently polls COM1 `0x3FD` and writes `0x3F8`; on AArch64 this must
  call the PL011-backed serial primitive (do not rely on `hw_inb`/`hw_outb` stubs,
  which would either loop or silently discard the kernel log).
- `PCI`: `read`/`write` use `0xCF8/0xCFC`; guard scanning (`scan_buses`, `devices`,
  `find*`, etc.) to return no devices on AArch64 (or implement ECAM later). This
  avoids thousands of config reads and prevents Bochs/framebuffer probing.
- `Port` exposes x86 port I/O to irb; keep for x86, but document/guard it on AArch64
  and expose serial helpers if useful.
- `Clock` delegates to `CmosRtc` (x86 CMOS); route to PL031 or a safe stub on
  AArch64 so `Clock.now` does not depend on absent CMOS ports.

### `lib/timer.rb`

- `SystemTimer.start`: add an architecture dispatch at the top. On AArch64 set up
  GIC + ARM Generic Timer at 100 Hz (e.g. `HW.hw_timer_start(HZ)` or an `ArmTimer`
  module using new system-register primitives), set `@source = 'ARM generic timer'`,
  and then unmask IRQs. Do **not** call `Pics.setup`, `LocalApic`, `start_pit`,
  `Acpi`, or `Serial.log` PIT messages on AArch64.
- `SystemTimer.command_line`: uses `HW.hw_multiboot`; on AArch64 read DTB
  `/chosen/bootargs` via `hw_bootargs` or return `""`; `timer=` command-line
  selection is x86-specific.
- `LocalApic`/`Pics` remain x86-only; `LocalApic.present?` must not be relied on to
  choose the timer. `LocalApic.micros_since_boot` is referenced by
  `apps/system_monitor.rb`; add an AArch64 counter path or guard that app.
- The timer IRQ must continue to call `alarm_handler(14)` from C on each tick so
  `Fluxpinel::STOP_TRAP`, `Scheduler#preempt`, and `Scheduler#stop_requested?`
  work unchanged.

### `lib/screen.rb`

- `Screen.open` on headless AArch64 must bypass `bochs?` (`PCI.find_class`,
  Bochs ports `0x1CE/0x1CF`), `firmware_framebuffer?` (`hw_boot_info` zeros), and
  `use_bochs`; either skip screen setup entirely in headless `main` or call
  `draw_unseen` with a safe `HW.hw_dma` buffer (keeping the `HostLink::SIZE`
  constant available). `bochs?` should return false on AArch64.
- If a DTB `simple-framebuffer` is added later, `use_firmware_framebuffer` can be
  used through `hw_map_screen`; not needed for headless milestone 1.
- `Display.mode` in `lib/gfx.rb` writes Bochs VBE ports; ensure it is not called on
  AArch64 (guard or no-op), and guard any screen-buffer access that assumes a
  firmware framebuffer.

### `os.rb`

- Keep requires safe to compile, but branch `RubyOS.main` for headless AArch64
  (detect via `HW.hw_arch == 1` and/or build/command-line headless flag):
  - call `SystemTimer.start` (new AArch64 path) and log `RubyOS: kernel up`;
  - create `@sched = Scheduler.new`;
  - skip `Screen.open`, `HostLink`, `Disk.find`/ATA/AHCI/NVMe, `NetworkCard.find`,
    `Usb.start`, `WM`, `Wallpapers`, `Preferences`, `Welcome`, disk/net/desktop
    tasks, and the x86 mouse unmask `HW.hw_outb(0xA1, 0xEF)`;
  - spawn a serial console/irb task (new `lib/headless.rb` or similar) that reads
    PL011 lines, uses `Fluxpinel.session`/`IrbLine`/`Program`, and writes replies and
    stdout to serial;
  - `RubyOS.reboot`: replace x86 `0x64`/`0xCF9` writes with `hw_reboot`/PSCI reset
    (guard x86 path).
- `RubyOS.wm` will be nil in headless mode; see scheduler guards below. `@files`/
  `@net` may be absent until virtio block/network drivers are added; the minimal
  headless console should not require them.

### `lib/sched.rb`, `lib/wm.rb`, `lib/program.rb`

- `Scheduler#stop_requested?` calls `RubyOS.wm.interrupt_key?`,
  `Scheduler#show_busy_notice` calls `RubyOS.wm.announce`, and
  `Scheduler#deliver_output` calls `RubyOS.wm.drain_stdout`; all must be guarded
  when `RubyOS.wm` is nil. In headless mode, serial Ctrl+C should set stop state or
  go through a small `RubyOS.interrupt_key?` hook, and `deliver_output` should drain
  `HW.hw_stdout` to serial/console sink.
- `Scheduler#run` uses `HW.hw_hlt` -> `wfi`; timer IRQ must wake it and deliver
  SIGALRM as above so preemption/Stop interrupts work for Fluxpinel irb tasks.
  `Fluxpinel::STOP_TRAP` uses signal 14 (`ALRM`), which is the same number on
  AArch64.
- `lib/program.rb` and `fluxpinel.rb` need no architecture logic if the timer and
  signal hook deliver SIGALRM and the scheduler/wm guards are in place.

### Other x86-driver Ruby files (guard or skip in headless main)

- `lib/rtc.rb`: CMOS port `0x70/0x71`; implement PL031 or stub on AArch64.
- `lib/acpi.rb`: searches Multiboot RAM/BIOS areas and reads ACPI tables; skip on
  AArch64 (DTB is the firmware description), or guard all entry points.
- `lib/gfx.rb` (`Display.mode` Bochs ports), `lib/input.rb` (PS/2 ports),
  `lib/usb/*` (PCI/xHCI), `lib/ata.rb`, `lib/ahci.rb`, `lib/nvme.rb`,
  `lib/rubyfs.rb` disk probing, `lib/network_card.rb` and NIC drivers: no x86
  PCI/port devices on QEMU `virt`; skip initialization in headless main and add
  guards to probes so launching an app/irb helper cannot fault or hang.
- `apps/system_monitor.rb`: `PreciseTime` reads PIT channel 0 via ports
  `0x43/0x40`; add AArch64 Generic Timer counter path or fall back to ticks.
- `apps/about.rb` hardcodes `x86-64` in its label; optional dynamic arch label
  later.

---

## 5. Suggested implementation order / acceptance checks

1. Add `arch/aarch64/boot.S`, `kernel.ld`, minimal `kernel.c` with DTB memory
   parse, PL011 output, and a halt loop; build with `build-aarch64.sh`; boot under
   `run-aarch64.sh` and confirm kernel log over serial.
2. Add EL1 MMU/page tables, exception vectors, SVC ABI, demand paging/guard
   faults, syscall coverage; boot Spinel/musl `_start` and reach `RubyOS.main`.
3. Add GICv2 + ARM Generic Timer 100 Hz IRQ and `ticks`; verify scheduler spin
   (`wfi`/timer wake) and `SystemTimer.source` on AArch64.
4. Add headless serial console + `Fluxpinel.session`/`IrbLine` tasks; verify simple
   expressions, Ctrl+C/stop/preempt, and `exit` over PL011 serial.
5. Run existing x86_64 `./build.sh`/tests to confirm the default port is unchanged;
   keep all guards additive and output directories separate.
