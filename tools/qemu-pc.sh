#!/bin/sh
# tools/qemu-pc.sh CASE [COMMAND...] : boots RubyOS in QEMU the way CASE says, waits, takes a
# screenshot (poc/out/pc-CASE.png) and prints the serial log. The cases are
# the machines a modern PC looks like, and the virtual machines that must
# keep working:
#   kernel      QEMU's -kernel, i440fx, standard VGA (drive.sh's defaults)
#   bios        the CD image by BIOS, standard VGA
#   uefi-std    the CD image by UEFI on q35, standard VGA (Bochs interface)
#   uefi-virtio the CD image by UEFI on q35, virtio-gpu: no Bochs interface
#   uefi-ramfb  the same with ramfb: the screen in RAM
#   uefi-cirrus the same with a Cirrus card (also no Bochs interface)
#   (virtio-gpu gives no framebuffer under UEFI: its firmware driver only
#   copies pictures, so GRUB has none to pass on and the screen stays dark)
#   uefi-nops2  uefi-ramfb without a PS/2 controller, a USB keyboard instead
#   uefi-usb    uefi-ramfb with the CD image as a USB stick
#   uefi-qxl    by UEFI with a QXL card: no Bochs interface known to RubyOS,
#               a firmware that sets any mode
#   uefi-3g     uefi-qxl with 3 GB: GRUB's tables may lie above the first GB
#   uefi-qxl-NAME  the same with poc/out/rubyos-NAME.iso, for example a
#               kernel that asks GRUB for a smaller or a larger mode
# BOOT_WAIT (default 150) seconds before the screenshot.
cd "$(dirname "$0")/.."
mkdir -p poc/out
case=$1; shift
[ $# -gt 0 ] || set -- '!sleep 1' # further arguments: drive.sh's commands
out=poc/out/pc-$case
uefi="-machine q35 -bios /usr/share/ovmf/bios.bin"
iso=/os/build/rubyos.iso
machine=
devices="-vga std"
disk=none
drive=
case $case in
  kernel) iso= ;;
  bios) ;;
  uefi-std) machine=$uefi ;;
  uefi-virtio) machine=$uefi; devices="-vga none -device virtio-gpu-pci" ;;
  uefi-ramfb) machine=$uefi; devices="-vga none -device ramfb" ;;
  uefi-cirrus) machine=$uefi; devices="-vga cirrus" ;;
  uefi-nops2) machine="-machine q35,i8042=off -bios /usr/share/ovmf/bios.bin"
    devices="-vga none -device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet" ;;
  uefi-usb) machine=$uefi; iso=firmware; disk=/os/build/rubyos.iso
    drive="-drive file=DISK,format=raw,if=none,id=stick,readonly=on" # the device needs the USB bus first
    devices="-vga none -device ramfb -device qemu-xhci -device usb-storage,drive=stick" ;;
  uefi-qxl) machine=$uefi; devices="-vga qxl" ;;
  uefi-3g) machine="$uefi -m 3072"; devices="-vga qxl" ;;
  uefi-qxl-*) machine=$uefi; iso=/os/poc/out/rubyos-${case#uefi-qxl-}.iso; devices="-vga qxl" ;;
  *) echo "unknown case $case" >&2; exit 1 ;;
esac
rm -f "$out.log" "$out.ppm" "$out.png"
# an image of its own: other checkouts may build rubyos-qemu without the cards used here
docker build -q -t rubyos-qemu-pc - < Dockerfile > /dev/null
docker run --rm -v "$PWD:/os" -e BOOT_WAIT="${BOOT_WAIT:-150}" -e RUBYOS_DISK="$disk" -e RUBYOS_DRIVE="$drive" -e RUBYOS_ISO="$iso" \
  -e RUBYOS_MACHINE="$machine" -e RUBYOS_DEVICES="$devices" rubyos-qemu-pc sh /os/drive.sh "$out" "$@"
python3 -c "from PIL import Image; Image.open('$out.ppm').save('$out.png')" 2>/dev/null || echo "no screenshot"
echo "--- serial log ($case)"
cat "$out.log"
