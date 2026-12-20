#!/bin/sh
# Makes build/rubyos.iso: an image on which GRUB boots build/rubyos.elf, by
# BIOS and by UEFI, from a CD or written as it is to a USB stick (a hybrid
# image: dd if=build/rubyos.iso of=/dev/sdX bs=4M).
# Needs grub-mkrescue with GRUB's BIOS and UEFI files, xorriso and mtools
# (Debian/Ubuntu: grub-pc-bin, grub-efi-amd64-bin, grub-common, xorriso,
# mtools), and ./build.sh run first.
#
#   qemu-system-x86_64 -m 512 -cdrom build/rubyos.iso -vga std
#   qemu-system-x86_64 -m 512 -cdrom build/rubyos.iso -machine q35 -bios /usr/share/ovmf/OVMF.fd
set -e
cd "$(dirname "$0")/.."
TREE=build/iso
rm -rf "$TREE"
mkdir -p "$TREE/boot/grub"
cp build/rubyos.elf "$TREE/boot/rubyos.elf"
# The kernel asks GRUB for a framebuffer of 1280x720 (boot.S): all_video lets
# GRUB set it by UEFI's GOP or by a BIOS's VBE. Where the firmware lacks that
# mode GRUB takes another ("auto": under UEFI mostly the screen's own, under
# a BIOS whatever its VBE offers, 640x480 in VirtualBox). gfxpayload in this
# file has no effect on a multiboot kernel; the request in boot.S decides.
cat > "$TREE/boot/grub/grub.cfg" <<'CONFIG'
set timeout=0
set default=0
insmod all_video
menuentry "RubyOS" {
  multiboot /boot/rubyos.elf
  boot
}
CONFIG
for p in i386-pc x86_64-efi; do
  [ -f "/usr/lib/grub/$p/modinfo.sh" ] || { echo "make-iso.sh: GRUB's $p files are missing (grub-pc-bin, grub-efi-amd64-bin)" >&2; exit 1; }
done
command -v mformat > /dev/null || { echo "make-iso.sh: mtools is missing; without it there is no UEFI boot" >&2; exit 1; }
# grub-mkrescue takes every platform GRUB has files for: here BIOS and UEFI.
# It writes the BIOS boot code, an EFI system partition and a partition
# table that firmware reads from a CD and from a USB stick alike.
# --locales= --themes= --fonts= keep the image small.
grub-mkrescue --locales= --themes= --fonts= -o build/rubyos.iso "$TREE" > build/iso.log 2>&1 || { cat build/iso.log; exit 1; }
rm -rf "$TREE"
ls -l build/rubyos.iso
