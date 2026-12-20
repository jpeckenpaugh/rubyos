#!/bin/sh
# tools/disk-check-vbox.sh sata|nvme [blank|foreign] : boots build/rubyos.iso twice in a
# throwaway VirtualBox VM whose 16 MB disk is on a SATA (AHCI) or an NVMe
# controller; the CD drive is on the SATA controller either way. Prints the
# disk lines of the serial log of each boot, then what is on the disk (blank)
# or whether it is unchanged (foreign). Screenshots: poc/out/rubyos-disk-*.png
mkdir -p poc/out
kind=${1:-sata}; contents=${2:-blank}
vm=rubyos-disk-$kind-$contents; out=$PWD/poc/out; base=$PWD/build/vbox; log=$out/$vm-serial.log
VBoxManage controlvm $vm poweroff >/dev/null 2>&1; sleep 1
VBoxManage unregistervm $vm --delete >/dev/null 2>&1
mkdir -p $base
rm -f $log $out/$vm.raw $out/$vm-after.raw
VBoxManage createvm --name $vm --ostype Other_64 --register --basefolder $base >/dev/null
VBoxManage modifyvm $vm --memory 512 --vram 32 --graphicscontroller vmsvga --ioapic on \
  --audio-enabled off --uart1 0x3F8 4 --uartmode1 file $log --nic1 none --boot1 dvd --boot2 none --mouse ps2
VBoxManage storagectl $vm --name SATA --add sata --controller IntelAhci --portcount 2 >/dev/null
# the disk: made as a raw image first, so a foreign one can be compared afterwards
dd if=/dev/zero of=$out/$vm.raw bs=1048576 count=16 2>/dev/null
if [ "$contents" = foreign ]; then
  printf 'another system was here' | dd of=$out/$vm.raw conv=notrunc 2>/dev/null
  printf '\125\252' | dd of=$out/$vm.raw bs=1 seek=510 conv=notrunc 2>/dev/null
fi
VBoxManage convertfromraw $out/$vm.raw $base/$vm/disk.vdi --format VDI >/dev/null
if [ "$kind" = nvme ]; then
  VBoxManage storagectl $vm --name NVMe --add pcie --controller NVMe --portcount 1 >/dev/null
  VBoxManage storageattach $vm --storagectl NVMe --port 0 --device 0 --type hdd --medium $base/$vm/disk.vdi
else
  VBoxManage storageattach $vm --storagectl SATA --port 1 --device 0 --type hdd --medium $base/$vm/disk.vdi
fi
VBoxManage storageattach $vm --storagectl SATA --port 0 --device 0 --type dvddrive --medium $PWD/build/rubyos.iso
for round in 1 2; do
  VBoxManage startvm $vm --type headless 2>&1 | tail -1
  sleep 50
  VBoxManage controlvm $vm screenshotpng $out/$vm-$round.png
  VBoxManage controlvm $vm poweroff >/dev/null 2>&1; sleep 3
  echo "--- serial, boot $round"; grep -a '^disk:\|^files:\|PANIC\|desktop' $log; : > $log
done
grep -iE 'guru|triple fault' $base/$vm/Logs/VBox.log | tail -3
VBoxManage storageattach $vm --storagectl SATA --port 0 --device 0 --medium none
VBoxManage clonemedium disk $base/$vm/disk.vdi $out/$vm-after.raw --format RAW >/dev/null
if [ "$contents" = foreign ]; then
  cmp -s $out/$vm.raw $out/$vm-after.raw && echo "foreign disk unchanged" || echo "FOREIGN DISK CHANGED"
else
  ruby tools/rubyfs.rb $out/$vm-after.raw ls
fi
VBoxManage unregistervm $vm --delete >/dev/null 2>&1
VBoxManage closemedium disk $out/$vm-after.raw >/dev/null 2>&1
rm -f $out/$vm.raw $out/$vm-after.raw
