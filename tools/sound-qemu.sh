#!/bin/sh
# tools/sound-qemu.sh NAME CODEC [MACHINE] : boots RubyOS in QEMU with an Intel HD
# Audio controller and CODEC (hda-duplex, hda-output, hda-micro) writing to
# poc/out/NAME.wav, presses Enter (the tour plays a tune) and records the
# serial log; then: python3 tools/wav_check.py poc/out/NAME.wav (pitch, gaps).
# CODEC AC97 plays through the AC97 instead, to compare. MACHINE, for example "q35", picks the chipset; q35 gets ich9-intel-hda.
# For UEFI: RUBYOS_ISO=/os/build/rubyos.iso and MACHINE "q35 -bios /usr/share/ovmf/bios.bin".
name=$1; codec=${2:-hda-duplex}; machine=${3:-pc}
hda=intel-hda; case "$machine" in q35*) hda=ich9-intel-hda;; esac
card="-device $hda -device $codec,audiodev=snd"
[ "$codec" = AC97 ] && card="-device AC97,audiodev=snd" # the old card, to compare
mkdir -p poc/out
docker build -q -t rubyos-qemu - < Dockerfile >/dev/null
docker run --rm -u "$(id -u):$(id -g)" -v $PWD:/os -e BOOT_WAIT=${BOOT_WAIT:-70} -e RUBYOS_DISK=none -e RUBYOS_ISO="$RUBYOS_ISO" \
  -e RUBYOS_MACHINE="-machine $machine" \
  -e RUBYOS_DEVICES="-vga std -audiodev wav,id=snd,path=/os/poc/out/$name.wav $card -netdev user,id=net -device rtl8139,netdev=net" \
  rubyos-qemu sh /os/drive.sh poc/out/$name '!sendkey ret' '!sleep 6' "!shot poc/out/$name-music" '!sleep 24' "!shot poc/out/$name-tour" '!sleep 20'
grep -i 'audio\|music\|sound' poc/out/$name.log
ls -la poc/out/$name.wav
