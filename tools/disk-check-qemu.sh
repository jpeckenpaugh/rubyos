#!/bin/sh
# tools/disk-check-qemu.sh NAME MACHINE DRIVE [blank|foreign] [SECOND]
#
# Boots RubyOS twice in QEMU on the same new 16 MB disk image
# (poc/out/NAME.img): the first boot writes a file "saved" from the Terminal,
# the second prints it. MACHINE and DRIVE are drive.sh's RUBYOS_MACHINE and
# RUBYOS_DRIVE ("DISK" stands for the image). "foreign" puts some bytes and a
# partition table's signature in the image's first sector; the image's
# checksum must then be the same afterwards. SECOND, if given, is a second
# image made foreign at poc/out/NAME-other.img, for DRIVE to attach as
# /os/poc/out/NAME-other.img: it must stay untouched too.
# ISO=1 boots build/rubyos.iso instead of the kernel file (needed for UEFI).
mkdir -p poc/out
name=$1; machine=$2; drive=$3; kind=${4:-blank}; second=$5
out=poc/out/$name
img=$out.img
other=$out-other.img
[ -n "$second" ] || other=

make_image() { # path kind
  rm -f "$1"
  dd if=/dev/zero of="$1" bs=1048576 count=0 seek=16 2>/dev/null
  if [ "$2" = foreign ]; then
    printf 'another system was here' | dd of="$1" conv=notrunc 2>/dev/null
    printf '\200\0\0\0\203' | dd of="$1" bs=1 seek=446 conv=notrunc 2>/dev/null # a partition entry
    printf '\125\252' | dd of="$1" bs=1 seek=510 conv=notrunc 2>/dev/null
  fi
}
make_image "$img" "$kind"
[ -z "$other" ] || make_image "$other" foreign
# the images that must stay as they are
watched=$other; [ "$kind" = foreign ] && watched="$img $watched"
before=$(cat $watched 2>/dev/null | sha256sum)

boot() {
  docker run --rm -v "$PWD:/os" -e BOOT_WAIT="${BOOT_WAIT:-70}" -e DRIVE_TIMEOUT=600 \
    -e RUBYOS_DISK="/os/$img" -e RUBYOS_MACHINE="$machine" -e RUBYOS_DRIVE="$drive" \
    ${ISO:+-e RUBYOS_ISO=/os/build/rubyos.iso} rubyos-qemu sh /os/drive.sh "$@"
}
boot "$out-1" "!dclick 66 46" "!sleep 5" "write saved written-on-$name" "!sleep 15"
boot "$out-2" "!dclick 66 46" "!sleep 5" "cat saved" "!sleep 5"

echo "== $name: first boot"; grep -a '^disk:\|^files:\|PANIC' "$out-1.log"
echo "== $name: second boot"; grep -a '^disk:\|^files:\|PANIC' "$out-2.log"
after=$(cat $watched 2>/dev/null | sha256sum)
if [ -n "$watched" ]; then
  [ "$before" = "$after" ] && echo "== $name: foreign image(s) unchanged" || echo "== $name: FOREIGN IMAGE CHANGED"
fi
[ "$kind" = foreign ] || { echo "== $name: on the image:"; ruby tools/rubyfs.rb "$img" ls; ruby tools/rubyfs.rb "$img" cat saved; echo; }
python3 -c "
from PIL import Image
for n in ('1', '2'):
    Image.open('$out-' + n + '.ppm').save('$out-' + n + '.png')
"
