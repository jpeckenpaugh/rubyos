# RubyOS Linux/AArch64 userspace target

This target runs the same RubyOS desktop as an ordinary static AArch64 Linux
process, so it can boot under Unkernel or any AArch64 Linux userspace with
Linux devices. It shares the Ruby side with the other ports and replaces the
bare-metal machine layer with `arch/linux-aarch64/kernel.c`.

## Build

Needs the `rubyos-aarch64` arm64 Alpine image (or an equivalent
aarch64-linux-musl toolchain), Ruby, and `./setup.sh` run once.

```sh
docker build -f Dockerfile.aarch64 -t rubyos-aarch64 .
docker run --rm --platform linux/arm64 -v "$PWD:/os" -w /os \
  -e RUBYOS_AARCH64_CC=gcc -e RUBYOS_AARCH64_NM=nm \
  rubyos-aarch64:latest ./build-linux-aarch64.sh
```

The output is `build-linux-aarch64/rubyos-linux-aarch64`: a static,
non-PIE AArch64 Linux ELF (musl `_start`/TLS, no interpreter). The build uses
`-D AARCH64 -D LINUX_AARCH64`, drops `boot.S`/`kernel.ld`, and keeps the
Spinel runtime, prism, X-ray and graph map steps. Existing x86-64, QEMU
AArch64 bare-metal and WASM builds are unchanged; the `LINUX_AARCH64` guards
keep `lib/virtio.rb` out and select `lib/linux.rb` (`LinuxDisk`) instead.

## Devices

- **Display:** `/dev/fb0`, 32 bpp XRGB8888 (or BGRX) via `FBIOGET_VSCREENINFO`
  and `FBIOGET_FSCREENINFO`, mmap'd and reported through `hw_boot_info`.
  Without `/dev/fb0` the desktop draws into memory (`draw_unseen`), sized by
  `RUBYOS_VIEWPORT_WIDTH`/`RUBYOS_VIEWPORT_HEIGHT` (default 1280x720).
  On Unkernel's Linux 4.19 kernel, `hw_hlt` polls `kwfb`'s private
  `KWFB_IOCTL_DESIRED` (`0x46F0`) ioctl; when the host's viewport size changes,
  RubyOS unmaps, calls `FBIOPUT_VSCREENINFO`, remaps the new buffer and
  resizes its desktop (`Screen.resize`/`WM.resize`) without a restart.
- **Input:** `/dev/input/event*`, nonblocking. Devices are classified by
  `EVIOCGBIT` as keyboard (`EV_KEY`), relative mouse (`EV_REL`) or absolute
  tablet (`EV_ABS`, scaled with `EVIOCGABS` to the viewport). Events become
  PS/2 Set 1 scancodes and 3-byte mouse packets for `lib/input.rb`.
- **Disk:** `RUBYOS_DISK` or `disk.img` (created and sized to 16 MiB when
  new/empty), 512-byte sectors via `pread`/`pwrite`, `fsync` on flush.
- **Timer:** `hw_ticks` is `CLOCK_MONOTONIC` at 100 Hz; `hw_hlt` waits in
  `ppoll` until the next 10 ms boundary (or input/EINTR). A 100 Hz `SIGALRM`
  interval timer is armed only once a real handler is installed; the link
  wraps `sigaction` so `SIG_DFL` becomes a no-op first. Spinel's
  `trap('ALRM')` preemption then works with real signals.
- **Console/stdout:** port `0x3F8` logs to stderr. A pipe is installed on fd 1
  and drained by `hw_stdout` for the desktop's stdout sink. Ports `0x70`/`0x71`
  emulate the BCD UTC CMOS clock; PS/2 and PCI read as absent.
- **Not present yet:** network and audio are stubbed (no network card; the
  AC97 driver falls back to silent playback).

## Under Unkernel

Unkernel's Linux 4.19.325 profile has the `kwfb` desired-mode ioctl and can
run this target as a distro:

```sh
# in the RubyOS checkout
docker run --rm --platform linux/arm64 -v "$PWD:/os" -w /os \
  -e RUBYOS_AARCH64_CC=gcc -e RUBYOS_AARCH64_NM=nm \
  rubyos-aarch64:latest ./build-linux-aarch64.sh
# package build-linux-aarch64/rubyos-linux-aarch64 as a kwroot ext4 image
# (busybox /bin/sh + /usr/local/sbin/kw-init execing /rubyos), then from Unkernel:
node js/cli.ts --distro vendor/build/rubyos.ext4 --display=1280x720 --mem 512
```

For the local page catalog, copy the image to
`vendor/kernels/linux-4.19/distro/rubyos.ext4`; the chooser then offers
Linux 4.19.325 → RubyOS. The Display window opens maximized, uses RubyOS's
Mobile/Tablet/Desktop width thresholds, and re-layouts live on viewport
changes. Network and audio are not yet available in this target.

`hw_arch()` returns 3 for this target, `hw_reboot()` exits the process, and
`hw_blk_*` are the file-disk hooks used by `LinuxDisk`.
