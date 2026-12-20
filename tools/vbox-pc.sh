#!/bin/sh
# tools/vbox-pc.sh FIRMWARE GRAPHICS [WAIT] : boots build/rubyos.iso in a
# throwaway VirtualBox VM (firmware bios or efi; graphics vmsvga, vboxvga or
# vboxsvga), waits WAIT seconds (default 70), takes a screenshot
# (poc/out/pcvbox-FIRMWARE-GRAPHICS.png), prints the serial log and deletes
# the VM. RUBYOS_TEST_ISO boots another image. Run it as the user whose
# VirtualBox it is.
cd "$(dirname "$0")/.."
mkdir -p poc/out
fw=${1:-efi}; gfx=${2:-vmsvga}; wait=${3:-70}
vm=rubyos-pc-$fw-$gfx; out=$PWD/poc/out; base=$PWD/build/vbox
VBoxManage controlvm "$vm" poweroff >/dev/null 2>&1
VBoxManage unregistervm "$vm" --delete >/dev/null 2>&1
rm -f "$out/pcvbox-$fw-$gfx.log" "$out/pcvbox-$fw-$gfx.png"
VBoxManage createvm --name "$vm" --ostype Other_64 --register --basefolder "$base" >/dev/null
VBoxManage modifyvm "$vm" --memory 512 --vram 32 --graphicscontroller "$gfx" --firmware "$fw" --ioapic on \
  --audio-driver null --audio-controller ac97 --audio-enabled on --audio-out on \
  --uart1 0x3F8 4 --uartmode1 file "$out/pcvbox-$fw-$gfx.log" --nic1 nat --nictype1 82540EM \
  --boot1 dvd --boot2 none --mouse ps2
VBoxManage storagectl "$vm" --name IDE --add ide --controller PIIX4 >/dev/null
VBoxManage storageattach "$vm" --storagectl IDE --port 1 --device 0 --type dvddrive --medium "${RUBYOS_TEST_ISO:-$PWD/build/rubyos.iso}"
VBoxManage startvm "$vm" --type headless 2>&1 | tail -1
sleep "$wait"
VBoxManage controlvm "$vm" screenshotpng "$out/pcvbox-$fw-$gfx.png"
VBoxManage showvminfo "$vm" --machinereadable | grep -E '^VMState=|VideoMode'
VBoxManage controlvm "$vm" poweroff >/dev/null 2>&1; sleep 3
echo "--- serial ($fw, $gfx)"; cat "$out/pcvbox-$fw-$gfx.log"
grep -iE 'guru|triple fault' "$base/$vm/Logs/VBox.log" | tail -3
VBoxManage unregistervm "$vm" --delete >/dev/null 2>&1
