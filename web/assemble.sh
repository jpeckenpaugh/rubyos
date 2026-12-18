#!/bin/sh
# Puts the pages together in OUT (default _site): web/, the WebAssembly
# kernel of wasm/build.sh (index.html), for pc.html build/rubyos.elf and
# QEMU Wasm from QEMU (default web/qemu, see build-qemu.sh), and the CD image
# of tools/make-iso.sh when it was built.
set -e
cd "$(dirname "$0")/.."
OUT=${1:-_site}
QEMU=${QEMU:-web/qemu}
rm -rf "$OUT"
mkdir -p "$OUT/qemu" "$OUT/rom" "$OUT/vendor"
cp web/*.html web/*.js web/style.css "$OUT/"
mkdir -p "$OUT/scenarios"
cp apps/checkers.rb "$OUT/scenarios/checkers.rb"
cp build-wasm/site/rubyos.js build-wasm/site/rubyos.wasm \
  build-wasm/site/rubyos32.js build-wasm/site/rubyos32.wasm "$OUT/"
cp web/vendor/* "$OUT/vendor/"
cp build/rubyos.elf "$OUT/"
cp build/rubyos.iso "$OUT/" 2>/dev/null || true
cp "$QEMU/out.js" "$QEMU/qemu-system-x86_64.wasm" "$QEMU/qemu-system-x86_64.worker.js" "$OUT/qemu/"
cp "$QEMU"/rom/* "$OUT/rom/"
cp "$QEMU/REVISION" "$OUT/qemu/" 2>/dev/null || true
cp screenshot.png "$OUT/" 2>/dev/null || true
ls -la "$OUT"
