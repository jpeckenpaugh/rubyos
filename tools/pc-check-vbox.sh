#!/bin/sh
# tools/pc-check-vbox.sh CASE : the integration test in VirtualBox. Makes a VM
# with tools/virtualbox.sh (its SATA disk, e1000, VMSVGA), adds a serial log
# (poc/out/vbox-CASE-N.log), and boots build/rubyos.iso twice, headless:
#   boot 1: opens the Terminal from the keyboard (Esc, Ctrl+Esc, t, Enter),
#           writes the file "saved", ifconfig, curl http://example.com/
#           (screenshot -1-terminal), then opens Music and plays (-1-music)
#   boot 2: prints "saved" (-2-terminal)
# Then prints what the logs say about the hardware and deletes the VM.
# CASE:
#   bios       tools/virtualbox.sh as it is: BIOS, PS/2, AC97
#   efi        UEFI, Intel HD Audio, keyboard and mouse on USB (xHCI)
#   efi-nvme   the same with the disk moved to an NVMe controller
# Run it as the user whose VirtualBox it is. The sound goes to VirtualBox's
# null audio driver; VBox.log tells whether the card's stream ran.
cd "$(dirname "$0")/.." || exit 1
case=$1
vm=RubyOS-check-$case
out=$PWD/poc/out/vbox-$case
mkdir -p poc/out
rm -f "$out"-*
VBoxManage controlvm "$vm" poweroff >/dev/null 2>&1
VBoxManage unregistervm "$vm" --delete >/dev/null 2>&1

firmware=bios; [ "$case" = bios ] || firmware=efi
RUBYOS_VM=$vm RUBYOS_VM_TYPE=headless RUBYOS_VM_FIRMWARE=$firmware tools/virtualbox.sh build/rubyos.iso | tail -1
VBoxManage controlvm "$vm" poweroff >/dev/null 2>&1; sleep 3 # only made here; the settings below need it off
folder=$(dirname "$(VBoxManage showvminfo "$vm" --machinereadable | sed -n 's/^CfgFile="\(.*\)"$/\1/p')")
VBoxManage modifyvm "$vm" --audio-driver null --uart1 0x3F8 4 --uartmode1 file "$out-serial.log"
if [ "$case" != bios ]; then
  VBoxManage modifyvm "$vm" --audio-controller hda --usbxhci on --keyboard usb --mouse usb
fi
if [ "$case" = efi-nvme ]; then
  VBoxManage storageattach "$vm" --storagectl SATA --port 0 --device 0 --medium none
  VBoxManage storagectl "$vm" --name NVMe --add pcie --controller NVMe --portcount 1
  VBoxManage storageattach "$vm" --storagectl NVMe --port 0 --device 0 --type hdd --medium "$folder/files.vdi"
fi

k() { VBoxManage controlvm "$vm" keyboardputscancode "$@"; sleep 1; }
type_line() { VBoxManage controlvm "$vm" keyboardputstring "$1"; k 1c 9c; sleep "${2:-4}"; }
terminal() {
  k 01 81                # Esc: the Welcome window
  k 1d 01 81 9d; sleep 2 # Ctrl+Esc: the start menu
  k 14 94                # t: the Terminal
  k 1c 9c; sleep 5       # Enter: start it
}
boot() { # N
  RUBYOS_VM=$vm RUBYOS_VM_TYPE=headless tools/virtualbox.sh build/rubyos.iso | tail -1
  sleep 75
  terminal
}
shot() { VBoxManage controlvm "$vm" screenshotpng "$out-$1.png"; }
off() { VBoxManage controlvm "$vm" poweroff >/dev/null 2>&1; sleep 3; mv "$out-serial.log" "$out-$1.log"; }

boot 1
type_line "write saved written-on-vbox-$case"
type_line ifconfig
type_line "curl http://example.com/" 12
shot 1-terminal
type_line "open Music" 5
k 39 b9; sleep 15 # Space: play
shot 1-music
off 1
cp "$folder/Logs/VBox.log" "$out-1-vbox.log" # the boot that played
boot 2
type_line "cat saved"
shot 2-terminal
off 2

for n in 1 2; do
  echo "=== $case, boot $n"
  grep -a -i 'kernel:\|screen\|timer\|input\|usb\|disk\|files\|net\|audio\|sound\|PANIC\|fault' "$out-$n.log"
done
echo "=== VBox.log of boot 1: faults, and the sound card's streams"
grep -iE 'guru meditation|triple fault' "$out-1-vbox.log" "$folder/Logs/VBox.log"
grep -E '/Devices/(hda|ichac97)/Stream[0-9]+/(Cfg/Hz|fRunning|offRead)' "$out-1-vbox.log" # offRead: bytes played
VBoxManage unregistervm "$vm" --delete >/dev/null 2>&1
