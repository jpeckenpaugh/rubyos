#!/bin/sh
# Builds build-linux-aarch64/rubyos-linux-aarch64: RubyOS's desktop as a
# static AArch64 Linux userspace ELF (run under Unkernel or any AArch64 Linux
# with /dev/fb0 and /dev/input/event*). Needs an aarch64-linux-musl-gcc (or
# an arm64 Linux gcc with musl, e.g. the rubyos-aarch64 Docker image) and
# setup.sh run once.
set -e
cd "$(dirname "$0")"
SP=$(cd "${SPINEL:-vendor/spinel}" && pwd)
FX=$SP/fluxpinel
CC=${RUBYOS_AARCH64_CC:-aarch64-linux-musl-gcc}
NM=${RUBYOS_AARCH64_NM:-${CC%gcc}nm}
OPT="-O2 -fno-pie -ffunction-sections -fdata-sections -ffp-contract=off -w"
INC="-I$SP/lib -I$SP/lib/regexp -I$SP/lib/regexp/shim"
B=$PWD/build-linux-aarch64
mkdir -p "$B/rt" "$B/prism"

# Spinel's runtime and prism, unmodified, against AArch64 musl
if [ ! -f "$B/rt.a" ]; then
  for o in $(ar t "$SP/lib/libspinel_rt.a"); do
    b=${o%.o}; f=$SP/lib/$b.c; [ -f "$f" ] || f=$SP/lib/regexp/$b.c
    $CC $OPT $INC -c "$f" -o "$B/rt/$o"
  done
  for f in "$SP"/vendor/prism/src/*.c "$SP"/vendor/prism/src/util/*.c; do
    $CC $OPT -I"$SP/vendor/prism/include" -I"$SP/vendor/prism/src" -c "$f" -o "$B/prism/$(basename "$f" .c).o"
  done
  ar rcs "$B/rt.a" "$B"/rt/*.o "$B"/prism/*.o
fi

# os.rb as a library with one entry, then the same steps as Fluxpinel's `make host`
"$SP/spinel" os.rb -c -o "$B/kernel_rb.c" --force --int-overflow raise \
  --cc="$CC" -D AARCH64 -D LINUX_AARCH64 \
  --ext-init fx_kernel_init --ext-entry RubyOS.main --ext-class all
tools/xray_passes.sh "$SP" "$B" > "$B/xray.log" 2>&1 & # what Spinel inferred, for the X-ray app (docs/XRAY.md)
XRAY_PASSES=$!
ruby tools/check_array_copies.rb "$B/kernel_rb.c"
sed '/^#include "spinel_rt.h"/q' "$B/kernel_rb.c" | grep '^#define' > "$B/kernel_defines.h" || true
ruby "$FX/tools/entry_gen.rb" RubyOS.main "$B/kernel_rb.h" > "$B/entries.c"
ruby "$FX/tools/ivar_gen.rb" "$B/kernel_rb.c" > "$B/ivars.c"
grep -q sp_user_coerce_hook_lib "$SP/lib/spinel_rt.h" && HOOK=-DFX_HOOK_LIB
grep -q sp_ext_send_kw "$SP/src/codegen.c" && KW=-DFX_EXT_KW
eval $CC $OPT -std=gnu11 -DSP_ONE_STRING -DSP_INT_OVERFLOW_MODE_RAISE -DFX_FFI=0 "'-D_IOC_SIZE(n)=(((n)>>16)&0x3fff)'" $HOOK $KW \
  -DFX_EMBED "'-DFX_PACKAGES_DIR=\"/@fluxpinel/packages\"'" "'-DFX_BUILTINS_DIR=\"/@fluxpinel/builtins\"'" \
  "'-DFX_LIB_DIR=\"/@fluxpinel/lib\"'" "'-DFX_VERSION=\"$(cat "$FX/VERSION")\"'" "'-DFX_SPINEL_REV=\"rubyos\"'" \
  "$(ruby "$FX/tools/engine_flags.rb" "$SP")" \
  -DFX_KERNEL=fx_kernel_init "'-DFX_KERNEL_MAIN=\"RubyOS.main\"'" \
  -I"$B" -I"$FX/src" -I"$FX/build" $INC -I"$SP/vendor/prism/include" \
  -include "$FX/src/kernel_prelude.h" -include "$B/kernel_rb.c" -include "$B/entries.c" -include "$B/ivars.c" \
  "$(cat "$FX/build/off.flags")" -c "$FX/src/main.c" -o "$B/ruby.o"

$CC -O2 -fno-pie -fno-stack-protector -fno-tree-loop-distribute-patterns -c arch/linux-aarch64/kernel.c -o "$B/kernel.o"
# X-ray's data: the signatures, the C and the size of each function, as one more object
wait $XRAY_PASSES || { cat "$B/xray.log"; exit 1; }
"$NM" -S "$B/ruby.o" > "$B/xray_sizes.txt"
ruby tools/xray.rb aarch64 "$B/kernel_rb.c" "$B/xray_symbols.json" "$B/xray.rbs" "$B/xray_sizes.txt" "$B/xray_data.c"
$CC -O2 -fno-pie -c "$B/xray_data.c" -o "$B/xray.o"
# X-ray's 2D map: the graph index projected to nodes, edges and a layout
ruby tools/graph_map.rb "${GRAPH_BIN:-graphify-out/graph.bin}" "$B/graph_map.c"
$CC -O2 -fno-pie -c "$B/graph_map.c" -o "$B/graph_map.o"
$CC -static -no-pie -Wl,--gc-sections -Wl,--build-id=none -Wl,--wrap=sigaction -Wl,-z,max-page-size=4096 \
  "$B/kernel.o" "$B/ruby.o" "$B/xray.o" "$B/graph_map.o" "$B/rt.a" -lm -s -o "$B/rubyos-linux-aarch64"
ls -l "$B/rubyos-linux-aarch64"
