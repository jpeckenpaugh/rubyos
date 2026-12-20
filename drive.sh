#!/bin/sh
# drive.sh OUT "cmd1" "cmd2"... : boot, type commands, screendump
out=$1; shift
key() {
  case "$1" in "") echo "sendkey spc 30"; return;; esac
  case "$1" in
    ' ') k=spc;; '.') k=dot;; ',') k=comma;; '-') k=minus;; '=') k=equal;; ';') k=semicolon;; "'") k=apostrophe;;
    '/') k=slash;; '[') k=bracket_left;; ']') k=bracket_right;; '\') k=backslash;;
    '!') k=shift-1;; '@') k=shift-2;; '#') k=shift-3;; '$') k=shift-4;; '%') k=shift-5;; '^') k=shift-6;; '&') k=shift-7;;
    '*') k=shift-8;; '(') k=shift-9;; ')') k=shift-0;; '_') k=shift-minus;; '+') k=shift-equal;; ':') k=shift-semicolon;;
    '"') k=shift-apostrophe;; '?') k=shift-slash;; '<') k=shift-comma;; '>') k=shift-dot;; '|') k=shift-backslash;;
    '~') k=shift-grave_accent;; '`') k=grave_accent;; '{') k=shift-bracket_left;; '}') k=shift-bracket_right;; [A-Z]) k=shift-$(echo "$1" | tr A-Z a-z);; *) k=$1;;
  esac
  echo "sendkey $k 30"
}
# Each argument: plain text is typed, then Enter. "~text" is typed without Enter.
# "!sleep N" waits, "!shot NAME" saves NAME.ppm now, "!home" puts the pointer at
# the top left, "!click X Y" clicks at (X, Y) from there, "!dclick X Y" twice;
# any other "!cmd" goes to the QEMU monitor as is ("!sendkey f5", "!mouse_move 10 0").
# BOOT_WAIT (seconds, default 15) is the wait before the first argument.
# RUBYOS_DISK is the disk image (default build/disk.img, made blank when missing;
# "none" boots without a disk). It is a path inside the container, under /os.
# RUBYOS_ISO boots that CD image (tools/make-iso.sh) instead of the kernel file;
#   "firmware": neither, the firmware boots a drive (a USB stick in RUBYOS_DRIVE).
# RUBYOS_MACHINE adds machine options, for example a modern PC with UEFI:
#   "-machine q35 -bios /usr/share/ovmf/bios.bin" (UEFI needs RUBYOS_ISO).
# RUBYOS_DEVICES replaces the devices (default: standard VGA, AC97, RTL8139).
#   for example "-vga none -device virtio-gpu-pci -device qemu-xhci -device usb-kbd".
#   Write paths in full: $out is not expanded inside it.
# RUBYOS_DRIVE replaces the disk options (default: the disk on IDE); "DISK" in
#   it stands for the image, for example "-drive file=DISK,format=raw,if=none,id=d0 -device nvme,drive=d0,serial=r".
disk=${RUBYOS_DISK:-/os/build/disk.img}
if [ "$disk" = none ]; then drive=; else
  [ -f "$disk" ] || dd if=/dev/zero of="$disk" bs=1048576 count=0 seek=16 2>/dev/null
  drive=$(echo "${RUBYOS_DRIVE:-"-drive file=DISK,format=raw,if=ide"}" | sed "s|DISK|$disk|g")
fi
devices=${RUBYOS_DEVICES:-"-vga std -audiodev wav,id=snd,path=/os/$out.wav -device AC97,audiodev=snd -netdev user,id=net -device rtl8139,netdev=net"}
boot="-kernel /os/build/rubyos.elf"
[ -z "$RUBYOS_ISO" ] || boot="-cdrom $RUBYOS_ISO -boot d"
[ "$RUBYOS_ISO" != firmware ] || boot= # the firmware boots what RUBYOS_DRIVE or RUBYOS_DEVICES give
type_text() { c=$1; i=1; while [ $i -le ${#c} ]; do key "$(printf %s "$c" | cut -c$i)"; sleep 0.08; i=$((i+1)); done; }
home() { for n in 1 2 3 4 5 6; do echo "mouse_move -400 -400"; sleep 0.05; done; }
moveto() { x=$1; y=$2; while [ $x -gt 0 ] || [ $y -gt 0 ]; do dx=$((x > 200 ? 200 : x)); dy=$((y > 200 ? 200 : y)); echo "mouse_move $dx $dy"; x=$((x - dx)); y=$((y - dy)); sleep 0.05; done; }
click() { echo "mouse_button 1"; sleep 0.15; echo "mouse_button 0"; sleep 0.15; }
{ sleep ${BOOT_WAIT:-15}
  for c in "$@"; do
    case "$c" in
      "!sleep "*) sleep ${c#!sleep } ;;
      "!shot "*) echo "screendump /os/${c#!shot }.ppm"; sleep 1 ;;
      "!home") home ;;
      "!click "*) home; set -- ${c#!click }; moveto $1 $2; sleep 0.3; click; sleep 1 ;;
      "!dclick "*) home; set -- ${c#!dclick }; moveto $1 $2; sleep 0.3; echo "mouse_button 1"; echo "mouse_button 0"; echo "mouse_button 1"; echo "mouse_button 0"; sleep 1 ;;
      "!"*) echo "${c#!}"; sleep 0.3 ;;
      "~"*) type_text "${c#\~}"; sleep 0.5 ;;
      *) type_text "$c"; echo "sendkey ret 30"; sleep 2 ;;
    esac
  done
  echo "screendump /os/$out.ppm"; sleep 1; echo quit; } | timeout ${DRIVE_TIMEOUT:-400} qemu-system-x86_64 -m 512 $RUBYOS_MACHINE $boot $drive -display none $devices -serial file:/os/$out.log -monitor stdio -no-reboot -d cpu_reset,guest_errors -D /os/$out.qemu >/dev/null 2>&1
