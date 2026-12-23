# RubyOS AArch64 Port

Headless port of RubyOS for QEMU `virt` (AArch64). The x86_64 build
(`build.sh`, `run.sh`, `boot.S`, `kernel.c`, `kernel.ld`) remains the default
and is not modified by this port.

## Prerequisites

- `aarch64-linux-musl-gcc` (and the matching `aarch64-linux-musl-nm` for
  X-ray sizes), or another AArch64 musl cross compiler set via
  `RUBYOS_AARCH64_CC`
- `qemu-system-aarch64`
- Host tools as for the x86_64 build: Ruby 3.4+, `make`, `gcc`, and Spinel /
  Fluxpinel fetched once with `./setup.sh`

On systems without a packaged musl cross compiler, use a prebuilt
`aarch64-linux-musl` toolchain (for example from musl.cc) or set
`RUBYOS_AARCH64_CC` to your compiler.

## Build

```sh
./setup.sh             # once
./build-aarch64.sh
```

The output is `build-aarch64/rubyos64.elf` (an ELF64 AArch64 image linked with
`arch/aarch64/kernel.ld` at `0x40080000`). The build uses `build-aarch64/`
and never touches the x86_64 `build/` directory.

Set `RUBYOS_AARCH64_CC=/path/to/aarch64-linux-musl-gcc` to override the
cross compiler (and optionally `RUBYOS_AARCH64_NM` for `nm`).

## Run

```sh
./run-aarch64.sh
```

This starts:

```sh
qemu-system-aarch64 -M virt,gic-version=2 -cpu cortex-a72 -m 512M \
  -nographic -serial mon:stdio -kernel build-aarch64/rubyos64.elf
```

Serial output goes to the terminal. Press `Ctrl-A x` to exit QEMU.

### Graphical desktop (ramfb)

The kernel programs QEMU's fw_cfg `etc/ramfb` device with a
1280x720x32bpp XRGB8888 framebuffer. Add `-device ramfb` to display it:

```sh
./run-aarch64.sh -device ramfb
# or with a QEMU window instead of -nographic:
RUBYOS_AARCH64_DISPLAY=cocoa ./run-aarch64.sh -device ramfb
```

With `-display none` the framebuffer can still be captured from the QEMU
monitor (`screendump build-aarch64/desktop.ppm`).

### Storage and networking (virtio-blk and virtio-net)

QEMU `virt` exposes virtio devices as virtio-mmio transports. Attach a
virtio-blk disk and a virtio-net card (with QEMU's user-mode network):

```sh
# A blank 16 MB disk; RubyFS formats it on first boot.
truncate -s 16M /tmp/test.img

./run-aarch64.sh \
  -device ramfb \
  -device virtio-keyboard-device \
  -device virtio-mouse-device \
  -device virtio-blk-device,drive=hd0 \
  -drive if=none,id=hd0,file=/tmp/test.img,format=raw \
  -device virtio-net-device,netdev=n0 \
  -netdev user,id=n0
```

The kernel logs each detected device before entering RubyOS:

```text
kernel: virtio-blk at 000000000a003a00 v1 capacity 0000000000008000 sectors
kernel: virtio-net at 000000000a003800 v1 mac 52:54:00:12:34:56
```

RubyOS then reports the disk and network card (`disk: virtio-blk: ...`,
`net: virtio-net, 52:54:00:12:34:56`) and DHCP over QEMU's user-mode network
should assign `10.0.2.15` (`net: address 10.0.2.15, gateway 10.0.2.2, DNS 10.0.2.3`).

Both legacy (v1) and modern (v2) virtio-mmio transports are supported. QEMU
defaults these devices to v1; add `-global virtio-mmio.force-legacy=false` to
exercise the v2 transport:

```sh
./run-aarch64.sh -global virtio-mmio.force-legacy=false \
  -device virtio-blk-device,drive=hd0 \
  -drive if=none,id=hd0,file=/tmp/test.img,format=raw \
  -device virtio-net-device,netdev=n0 -netdev user,id=n0
```

Environment overrides:

| Variable | Default | Meaning |
|---|---|---|
| `RUBYOS_AARCH64_QEMU` | `qemu-system-aarch64` | QEMU binary |
| `RUBYOS_AARCH64_CPU` | `cortex-a72` | `-cpu` model |
| `RUBYOS_AARCH64_MEM` | `512M` | `-m` guest RAM |
| `RUBYOS_AARCH64_GIC` | `2` | GIC version in `-M virt,gic-version=...` |
| `RUBYOS_AARCH64_DISPLAY` | unset | `-display` backend (headless when unset) |

## Current milestone status

Implemented in `arch/aarch64/`:

- Headless kernel boot on QEMU `virt` (`boot.S`, `kernel.ld`, `kernel.c`)
- PL011 serial output (and basic serial input primitives)
- GICv2 initialization and IRQ dispatch (minimal GICv3 path also present)
- ARM Generic Timer at 100 Hz driving ticks and SIGALRM
- DTB parsing for RAM ranges, `/chosen` bootargs, GIC/timer config, and
  optional `simple-framebuffer` boot info
- EL1 page tables, demand paging, guard-page SIGSEGV, SVC syscall ABI, and
  entry into the Spinel/musl runtime
- virtio-mmio input (v1 and v2): virtio keyboards, mice and tablets are
  translated into the PS/2 byte rings consumed by `lib/input.rb`
- virtio-mmio storage (v1 and v2): virtio-blk read/write/flush through
  `lib/virtio.rb` (`VirtioBlk`), used by `Disk.find` and RubyFS
- virtio-mmio networking (v1 and v2): virtio-net MAC, TX and RX through
  `lib/virtio.rb` (`VirtioNet`), used by `NetworkCard.find` and the network
  stack

Not yet complete: the headless Fluxpinel `irb` serial console and the
remaining items in `docs/AARCH64_PORT.md`.
