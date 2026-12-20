# Files on disk

RubyOS keeps its files on a disk: an IDE disk, a SATA disk or an NVMe SSD. All of it is Ruby:

| File | What it is |
|------|------------|
| `lib/disk.rb` | `Disk`: what RubyFS needs from a disk, and `Disk.find`, which picks one (below). `DmaDisk`: what the AHCI and NVMe drivers share, sectors of 512 bytes on blocks of 512 or 4096 |
| `lib/ata.rb` | `AtaDisk`: the IDE driver. PIO mode, LBA28, polling (no interrupt): IDENTIFY, READ SECTORS, WRITE SECTORS, CACHE FLUSH on ports `0x1F0`–`0x1F7` and `0x3F6` |
| `lib/ahci.rb` | `AhciController`, `AhciDisk`: SATA through an AHCI controller (PCI class 01:06:01), polled: BIOS/OS handoff, the firmware's command engine stopped, IDENTIFY, READ/WRITE DMA EXT, FLUSH CACHE EXT, one command slot. CD drives and disks of 4096-byte sectors are left alone |
| `lib/nvme.rb` | `NvmeDisk`: an NVMe controller (PCI class 01:08:02), polled: reset, admin queues, Identify, one I/O queue pair, Read, Write, Flush; the first active namespace, blocks of 512 to 4096 bytes |
| `lib/hw.rb` (`PCI`) | PCI devices on every bus (an SSD on a real PC sits behind a bridge, on a bus of its own) |
| `lib/rubyfs.rb` | `RubyFS`: the format below |
| `lib/files.rb` | `FileStore` (`RubyOS.files`): the files in memory, and when they go to the disk |

`run.sh` and `drive.sh` attach `build/disk.img`, a 16 MB raw image that they create blank when it
is missing (`RUBYOS_DISK=path` names another one, `RUBYOS_DISK=none` boots without a disk). By hand:
`-drive file=build/disk.img,format=raw,if=ide`.

`tools/rubyfs.rb IMAGE ls | cat NAME | put NAME | rm NAME` reads and changes an image from the host
with the same `lib/rubyfs.rb`, while RubyOS is not running on it (like RubyOS, it formats a blank image).

## Which disk

`Disk.find` asks every driver for its disks, in this order: the IDE disk, the SATA disks (port by
port), the NVMe SSDs. It only reads (the first 128 KB of each) and logs a `disk:` line per disk on
the serial port, then takes the first disk that holds a RubyFS volume, else the first blank one,
else the first one there is, which RubyFS then refuses to write to. So on a PC whose SSD holds
another system and that has a second, blank disk, RubyOS uses the blank one and never writes to the
SSD; with only the SSD, the files stay in memory.

In QEMU, a SATA disk on the q35 machine: `-machine q35 -drive file=DISK,format=raw,if=none,id=d0
-device ide-hd,drive=d0,bus=ide.0`; an NVMe SSD: `-drive file=DISK,format=raw,if=none,id=d0 -device
nvme,drive=d0,serial=rubyos` (with `,logical_block_size=4096,physical_block_size=4096` for 4 KB
blocks). `tools/disk-check-qemu.sh` boots twice with such options and checks that a file written in
the first boot is there in the second, and that a foreign image is unchanged;
`tools/disk-check-vbox.sh sata|nvme [blank|foreign]` does the same in VirtualBox. `tools/pc-check-qemu.sh modern-ahci|modern-nvme`
and `tools/pc-check-vbox.sh` test the disk together with the rest of a PC's hardware.

## What happens when

- **Boot.** `FileStore` mounts the disk and reads every file into memory. Apps only ever work on
  the copies in memory, so nothing in an app waits for the disk.
- **A change** (`files[name] = text`, `files.delete(name)`) is noted and written by the `disk` task
  a moment later, one 4 KB block each time the scheduler comes around. Removals go first, so a
  rename on a full disk works. After the last change the disk is told to empty its write cache.
- **Reboot** (the Terminal's `reboot`, Restart in the start menu) calls `RubyOS.reboot`, which
  writes what is still waiting (`files.flush`) before it resets the machine.

What the disk turned out to be decides the rest:

| The disk | What RubyOS does |
|----------|------------------|
| none (`RUBYOS_DISK=none`) | files in memory, the default files |
| blank: the first 128 KB are zero | formats it, writes the default files (`motd`, `todo`, `hello.rb`), a toast says so |
| a RubyFS volume | loads its files; the default files are not created again |
| anything else, or a volume that fails a check | never writes to it; files in memory, a toast says so |
| stops answering (an error or a 3 s timeout) | never touches it again; files in memory, a toast says so |

`RubyOS.files.persistent?` tells which it is, `files.storage` says it in words (the Files app's
status bar shows that), `files.unsaved?` whether changes are still waiting, and
`files.disk_free_bytes` / `files.disk_bytes` give the room. To take over a disk that RubyOS refused,
type `files.format_disk` at the `irb` prompt: it erases nothing, but names the disk and its model.
Then `files.format_disk('MODEL')`, with that model typed out, erases the disk and saves the files in
memory to it. On a PC the refused disk is usually the SSD with the PC's own system on it, so look at
the name first: formatting it destroys that system.

A file that does not fit (disk full, 128 files, a name over 48 bytes) stays in memory, with a
toast; one that was left out for lack of room is tried again after the next removal.

## In the browser

The WebAssembly port has the same disk: `wasm/disk.c` is an IDE disk of 8 MB as far as the driver uses
one, so `lib/ata.rb` and `lib/rubyfs.rb` run unchanged. Its sectors are in the kernel's memory. The
page (`web/disk.js`) shares that memory: it stores the whole image in the browser's IndexedDB each
time the driver empties the write cache, and hands the stored image back when the kernel starts. So
files survive a reload, a `reboot`, and closing the browser, for as long as the browser keeps the
site's data. `?disk=new` in the address erases the stored image and starts on a blank disk. The
emulated PC (`pc.html`) has no disk.

## The format (RubyFS, version 1)

Blocks are 4096 bytes (8 sectors). Numbers are 32 bits, low byte first. A volume has at least 64
blocks and at most 16,384 (64 MB); on a larger disk the rest is unused.

| Blocks | Contents |
|--------|----------|
| 0 | the superblock |
| 1–2 | the directory: 128 entries of 64 bytes |
| 3 … `data start` − 1 | the block table: one number per block of the volume |
| `data start` … | file contents |

**Superblock**, the rest of the block is zero:

| Offset | | Value |
|--------|-|-------|
| 0 | magic, 8 bytes | `RubyOSFS` |
| 8 | version | 1 |
| 12 | block size | 4096 |
| 16 | blocks in the volume | |
| 20 | first directory block | 1 |
| 24 | directory blocks | 2 |
| 28 | first table block | 3 |
| 32 | table blocks | blocks in the volume × 4 / 4096, rounded up |
| 36 | data start | 3 + table blocks |
| 40 | checksum of bytes 0–39 | |

**Directory entry:**

| Offset | | |
|--------|-|-|
| 0 | name, 48 bytes | UTF-8, padded with zero bytes; a first byte of zero means the entry is free |
| 48 | size in bytes | |
| 52 | first block | 0 for an empty file |
| 56 | checksum of the contents | |
| 60 | unused | 0 |

**Block table:** entry *n* belongs to block *n*: the number of the next block of the same file,
`0xFFFFFFFF` for a file's last block, 0 for a free block. Entries of the blocks before the data
start are unused. A file of *s* bytes is a chain of ⌈*s* / 4096⌉ blocks; the unused end of the
last block is zero.

**Checksums** are 32-bit FNV-1a: start with `0x811C9DC5`; for every byte, XOR it in, then multiply
by `0x01000193` and keep the low 32 bits.

### Order of writes

A file is saved in this order: its contents, into free blocks; the table sectors with its chain;
the directory sector with its entry (one sector, so one write); then the table sectors where the
blocks of the version it replaces become free. A removal clears the entry first and frees the
blocks after. If the power goes in between, the directory still names the old version or already
names the new one, and each is complete.

That makes the directory the truth about which blocks are in use. At mount, every block that no
file's chain reaches is free, whatever its table entry says, so blocks left behind by a cut-off
save come back.

One exception: when the new version of a file only fits in the room its old version takes, the
old one is removed first. A power cut during that save loses the file.

### Checks at mount

The volume is used only if all of this holds; otherwise the disk is left as it is:

- the superblock's checksum is right, the version is 1, and every other field is what the format
  gives for a volume of that many blocks, which fit on the disk;
- no two entries have the same name;
- every file's chain has exactly the blocks its size needs, each inside the data area and in no
  other chain, and ends with `0xFFFFFFFF`.

A file whose contents do not match its checksum is not loaded (a toast counts them); its entry and
blocks stay as they are until a file of that name is saved or deleted.

## Limits

- All files are read into memory at boot; the disk is a place to keep them, not a way to have
  more files than memory.
- One disk, the master on the primary IDE channel. No partitions: the volume starts at sector 0.
- No directories, dates or permissions. 128 files, names up to 48 bytes, 64 MB.
- Transfers are polled PIO, a 16-bit word at a time, a 4 KB block per scheduler round when writing
  behind. Measured in QEMU with an emulated CPU on a busy host: mounting and loading 5 files
  (40 KB) took 140 ms at boot, checking and formatting a blank 16 MB disk 170 ms. Loading happens before the
  desktop is drawn, so many megabytes of files make the boot longer.
- A change is on the disk a moment later, not at once: `reboot` and Restart wait for it, closing
  the QEMU window in that moment loses the change (never the older version of the file).
- Ending the `disk` task in the System Monitor stops writing behind until the next reboot command
  (which still flushes).

## Tests

`ruby test/rubyfs_test.rb` runs `RubyFS` and `FileStore` on the host against a disk in an Array:
a blank disk, reboots, files larger than a block, a full disk, a full directory, renames, foreign
and damaged disks, a disk that fails, and a save cut off before its directory entry.
