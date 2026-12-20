#!/bin/sh
# tools/pc-check-qemu.sh CASE : the integration test of RubyOS on a PC-like
# machine in QEMU. Boots build/rubyos.iso twice on a new 16 MB disk image
# (poc/out/check-CASE.img) and drives the desktop through drive.sh:
#   boot 1: closes Welcome, opens the Terminal, writes the file "saved",
#           ifconfig, curl http://example.com/ (screenshot -1-terminal),
#           drags the Terminal by its title bar (screenshot -1-drag), then
#           counts in irb the ticks in 30 seconds of the CMOS clock (QEMU's
#           CMOS clock follows the host's): about 3000 when the timer is right
#           (the last screenshot, -1).
#   boot 2: prints "saved" (screenshot -2-terminal), opens Music and plays
#           (the sound goes to poc/out/check-CASE-2.wav; the last screenshot, -2).
# Then prints the serial logs' lines about the hardware, and converts the
# screenshots to PNG.
# CASE:
#   default      QEMU's default PC by BIOS: i440fx, standard VGA (Bochs
#                interface), PS/2, IDE disk, RTL8139, AC97
#   modern-ahci  q35 by UEFI (OVMF), no PS/2 controller, a keyboard and a
#                mouse on USB behind a hub (xHCI), the screen the firmware set
#                up (ramfb: no Bochs interface, no PCI display), a SATA disk
#                (AHCI), Intel HD Audio, an Intel 82574L (e1000e)
#   modern-nvme  the same with the disk on NVMe
# GPU replaces the modern cases' display ("-device virtio-gpu-pci", "-vga qxl").
# BOOT_WAIT (seconds before the first key; default 60, 150 by UEFI).
cd "$(dirname "$0")/.." || exit 1
case=$1
out=poc/out/check-${NAME:-$case} # NAME: another name for the results, as for a GPU variant
img=$out.img
mkdir -p poc/out
rm -f "$img" "$out"-*.ppm "$out"-*.png "$out"-*.log "$out"-*.wav
dd if=/dev/zero of="$img" bs=1048576 count=0 seek=16 2>/dev/null

uefi="-machine q35,i8042=off -bios /usr/share/ovmf/bios.bin"
usb="-device qemu-xhci,id=xhci -device usb-hub,bus=xhci.0,port=1 \
-device usb-kbd,bus=xhci.0,port=1.1 -device usb-mouse,bus=xhci.0,port=1.2"
net_e1000e="-netdev user,id=net -device e1000e,netdev=net"
case $case in
  default) machine=; wait=60; drive=
    devices() { echo "-vga std -audiodev wav,id=snd,path=/os/$1.wav -device AC97,audiodev=snd -netdev user,id=net -device rtl8139,netdev=net"; } ;;
  modern-ahci|modern-nvme) machine=$uefi; wait=150
    if [ "$case" = modern-ahci ]; then
      drive="-drive file=DISK,format=raw,if=none,id=d0 -device ide-hd,drive=d0,bus=ide.0" # q35's ide.0 is its AHCI controller
    else
      drive="-drive file=DISK,format=raw,if=none,id=d0 -device nvme,drive=d0,serial=rubyos"
    fi
    devices() { echo "${GPU:--vga none -device ramfb} $usb -audiodev wav,id=snd,path=/os/$1.wav -device ich9-intel-hda -device hda-duplex,audiodev=snd $net_e1000e"; } ;;
  *) echo "unknown case $case" >&2; exit 1 ;;
esac

# counts the ticks between two changes of the CMOS clock's seconds, 30 seconds apart
ticks="s=Clock.second; nil while Clock.second==s; t=Port.ticks; n=0; while n<30; s=Clock.second; \
nil while Clock.second==s; n+=1; end; [SystemTimer.source, Port.ticks-t]"

docker build -q -t rubyos-qemu-pc - < Dockerfile > /dev/null
boot() { # NAME, then drive.sh's commands
  name=$1; shift
  docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/os" -e BOOT_WAIT="${BOOT_WAIT:-$wait}" -e DRIVE_TIMEOUT=900 \
    -e RUBYOS_ISO=/os/build/rubyos.iso -e RUBYOS_DISK="/os/$img" -e RUBYOS_DRIVE="$drive" \
    -e RUBYOS_MACHINE="$machine" -e RUBYOS_DEVICES="$(devices "$name")" rubyos-qemu-pc sh /os/drive.sh "$name" "$@"
}
# The Terminal's title bar: at about (600, 75) on the 1280 x 720 desktop, at
# (360, 15) on ramfb's 800 x 600. The drag moves it 200 right and 100 down.
title_x=600; title_y=75
[ "$case" != default ] && [ -z "$GPU" ] && { title_x=360; title_y=15; }
boot "$out-1" "!sendkey esc" "!sleep 2" "!dclick 66 46" "!sleep 10" \
  "write saved written-on-$case" "ifconfig" "curl http://example.com/" "!sleep 20" "!shot $out-1-terminal" \
  "!home" "!mouse_move $((title_x / 2)) $title_y" "!mouse_move $((title_x - title_x / 2)) 0" "!sleep 1" "!mouse_button 1" "!mouse_move 100 50" "!mouse_move 100 50" \
  "!mouse_button 0" "!sleep 3" "!shot $out-1-drag" \
  "irb" "!sleep 5" "$ticks" "!sleep 60"
boot "$out-2" "!sendkey esc" "!sleep 2" "!dclick 66 46" "!sleep 10" "cat saved" "!sleep 3" "!shot $out-2-terminal" \
  "open Music" "!sleep 8" "!sendkey spc" "!sleep 30"

for n in 1 2; do
  echo "=== $case, boot $n"
  grep -a -i 'kernel:\|screen\|timer\|input\|usb\|disk\|files\|net\|audio\|sound\|PANIC\|fault' "$out-$n.log"
done
ls -l "$out"-*.wav 2>/dev/null
python3 -c "
import glob
from PIL import Image
for p in glob.glob('$out-*.ppm'):
    Image.open(p).save(p[:-4] + '.png')
"
