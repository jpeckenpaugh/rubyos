#!/bin/sh
# Boots the AArch64 RubyOS kernel in QEMU virt (headless by default).
# Add QEMU flags as arguments, e.g. `./run-aarch64.sh -device ramfb` for
# the fw_cfg ramfb desktop.  Set RUBYOS_AARCH64_DISPLAY (e.g. cocoa or gtk)
# to open a window instead of -nographic.
# Overrides: RUBYOS_AARCH64_QEMU, RUBYOS_AARCH64_CPU, RUBYOS_AARCH64_MEM,
# RUBYOS_AARCH64_GIC, RUBYOS_AARCH64_DISPLAY.
cd "$(dirname "$0")"
QEMU=${RUBYOS_AARCH64_QEMU:-qemu-system-aarch64}
CPU=${RUBYOS_AARCH64_CPU:-cortex-a72}
MEM=${RUBYOS_AARCH64_MEM:-512M}
GIC=${RUBYOS_AARCH64_GIC:-2}
if [ -n "${RUBYOS_AARCH64_DISPLAY:-}" ]; then
  exec "$QEMU" -M "virt,gic-version=$GIC" -cpu "$CPU" -m "$MEM" \
    -display "$RUBYOS_AARCH64_DISPLAY" -serial mon:stdio \
    -kernel build-aarch64/rubyos64.elf "$@"
fi
exec "$QEMU" -M "virt,gic-version=$GIC" -cpu "$CPU" -m "$MEM" \
  -nographic -serial mon:stdio -kernel build-aarch64/rubyos64.elf "$@"
