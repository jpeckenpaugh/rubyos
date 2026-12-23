# RubyOS

A small x86-64 operating system written in Ruby, with a graphical desktop. The kernel is compiled
ahead of time by [Spinel](https://github.com/matz/spinel), and
[Fluxpinel](https://github.com/matz/spinel/tree/master/fluxpinel), HASUMI Hitoshi's Ruby interpreter
on Spinel's runtime, runs Ruby typed or written while the system runs. It boots in QEMU with no
Linux underneath.

![RubyOS running in QEMU: Code, Files and Music](screenshot.png)

This is an experiment to find out how far it can go, not a system to use for real work.

**Try it in the browser: https://rubyos.net/** (fork of [Largo/rubyos](https://github.com/Largo/rubyos); how: see [In the browser](#in-the-browser)).

## Browser Experiences, Edge INDEX & Wire (v0.3.1 – v0.3.3)

- **PC Hardware & Upstream Merge (`v0.3.3`):** Merged upstream Largo/rubyos pc-modern support: UEFI/firmware framebuffer, xHCI USB keyboards and mice, AHCI/NVMe disks, Intel HD Audio, more network cards, local APIC timer with PIT fallback, and safer disk selection. The standalone WASM build also now copies `sync.js` and skips PS/2 probing in the browser. Browser, Open Graph, and Wire URLs migrated to `rubyos.net` / `wire.rubyos.net`.
- **Multi-Display & Experiences (`v0.3.1`):** Boot independent `Desktop` (`1280×720`), `Tablet` (`768×1024`), and `Mobile` (`360×480`) RubyOS WebAssembly instances side by side via `?views=desktop,tablet,mobile`, or launch curated scenarios from **Choose an Experience**:
  - **QA & Debug:** `checkers.rb` in Code, X-ray kernel map, and Checkers.
  - **Gamer:** Byte-Y-Mice, Chess, and Checkers across three devices.
  - **Math Homework:** Notes and Calculator.
- **INDEX Integration (Edge-Injected):** The floating **INDEX, network assistant** (`idx.js`) is injected at the CDN edge by a Cloudflare Worker rather than bundled in this repo; [`web/native.js`](web/native.js) exposes the host bridge so INDEX can launch devices and drive scenarios ("Take the wheel").
- **Wire — 10 fps Deterministic Sync (`v0.3.2`):** Instead of streaming pixels, RubyOS replicates `(w0, w1)` input events from `sendEvent` at a 10 fps (100 ms) cadence (with 2 s idle heartbeats) so a second browser replays the exact same session locally:
  - **Local 2-tab:** `?sync=local&role=host|viewer&session=<id>` (`BroadcastChannel`).
  - **Cross-machine:** `?sync=ws&ws=wss://wire.rubyos.net/ws&role=host|viewer&session=<id>` (Cloudflare Worker + `SyncRoom` & `WireRegistry` Durable Objects with 24h SQLite persistence).
  - **Wire UI:** Use the top-bar **Wire** button to **Transmit** (auto-generated/custom Wire IDs, optional **Public** listing) or **Browse Wires** (join live or 24h recorded public sessions).
- **Selectable `wasm32` Low-Mem Build & Fallback (`v0.3.2`):** Choose **Default (wasm64)** or **Low-Mem (wasm32)** (`128MB` initial / `512MB` max) from the top-bar selector or `?wasm=32|64`. If `wasm64` fails to instantiate (e.g., memory-constrained devices), the host automatically falls back to `rubyos32.wasm`.

## AArch64 (ARM64) Port — QEMU `virt`

RubyOS also builds and runs natively on **AArch64** (`qemu-system-aarch64 -M virt`), keeping all existing x86-64 files untouched:

- **Kernel & boot:** [`arch/aarch64/boot.S`](arch/aarch64/boot.S), [`arch/aarch64/kernel.ld`](arch/aarch64/kernel.ld), and [`arch/aarch64/kernel.c`](arch/aarch64/kernel.c) (EL1 setup, MMU identity map, exception vectors, PL011 UART0, GICv2, ARM Generic Timer at 100 Hz, DTB parser, musl AArch64 syscalls).
- **Display:** QEMU `ramfb` (`1280×720×32bpp` via `fw_cfg`).
- **Input:** `virtio-mmio` `virtio-input` (v1 and v2) for keyboard, mouse, and tablet.
- **Storage & networking:** `virtio-mmio` `virtio-blk` (RubyFS persistent disk) and `virtio-net` (DHCP), exposed via AArch64-guarded [`lib/virtio.rb`](lib/virtio.rb).
- **Build & run:** [`build-aarch64.sh`](build-aarch64.sh), [`run-aarch64.sh`](run-aarch64.sh), [`Dockerfile.aarch64`](Dockerfile.aarch64), and full instructions in [`arch/aarch64/README.md`](arch/aarch64/README.md) (design notes in [`docs/AARCH64_PORT.md`](docs/AARCH64_PORT.md)).

```sh
# Build in Docker (native arm64 Alpine)
docker build -f Dockerfile.aarch64 -t rubyos-aarch64 .
docker run --rm -v "$PWD:/os" -e RUBYOS_AARCH64_CC=gcc -e RUBYOS_AARCH64_NM=nm rubyos-aarch64 ./build-aarch64.sh

# Run with Cocoa window on macOS (after `brew install qemu`)
dd if=/dev/zero of=build-aarch64/disk.img bs=1m count=16
RUBYOS_AARCH64_DISPLAY=cocoa ./run-aarch64.sh \
  -device ramfb \
  -device virtio-keyboard-device \
  -device virtio-mouse-device \
  -device virtio-blk-device,drive=hd0 \
  -drive if=none,id=hd0,file=build-aarch64/disk.img,format=raw \
  -device virtio-net-device,netdev=n0 -netdev user,id=n0
```

### Linux/AArch64 userspace target

RubyOS also builds as a static AArch64 Linux ELF (`build-linux-aarch64/rubyos-linux-aarch64`)
that runs the desktop as a normal process under Unkernel or AArch64 Linux, using `/dev/fb0`,
`/dev/input/event*`, a file-backed RubyFS disk (`RUBYOS_DISK` or `disk.img`) and a 100 Hz
`SIGALRM` timer. Build it with [`build-linux-aarch64.sh`](build-linux-aarch64.sh); see
[`arch/linux-aarch64/README.md`](arch/linux-aarch64/README.md) for devices, environment
variables and packaging it as an Unkernel Linux 4.19 distro. Under Unkernel the Display
window opens maximized, follows the viewport through RubyOS's Mobile/Tablet/Desktop layout
thresholds, and resizes the desktop live when the viewport changes. Network and audio are
absent for now.

## The desktop

Everything on the screen is drawn by Ruby, pixel by pixel: the wallpaper, anti-aliased text in
DejaVu fonts, windows with shadows and rounded corners, a frosted taskbar, the start menu and the
mouse pointer. Double-click an icon or use the start menu.

| App | What it does |
|-----|--------------|
| Terminal | A shell with history (↑ ↓), line editing, Tab completion and scrollback; `help` explains each command, `run FILE` runs a Ruby file, `install FILE` puts a live app into the start menu, `irb` is a prompt on the running kernel; `ping`, `host`, `curl`, `weather` and `ntp` use the network, and `tcpdump` prints its packets as they pass |
| Code | A Ruby editor: syntax highlighting (also across lines: heredocs, `=begin`, open strings), auto-indent, brackets that close and show their partner, find (Ctrl+F), go to line (Ctrl+G), undo and redo. **F5** runs the file with Fluxpinel and shows the output, the result or the error; a file with an app in it gets a window ([Live apps](#live-apps)). In the browser, **F8** copies a [share link](#share-links) to the program |
| Files | Lists, previews, sorts, renames, duplicates and deletes files; `.rb` files open in Code, `.paint` files in Paint |
| Music | A player for eight public-domain tunes in two to four voices, played by a synthesizer and a sound card driver (AC97 or Intel HD Audio), both in Ruby; repeat and shuffle |
| Calculator | With operator precedence, parentheses and percent as on a pocket calculator (200 + 10 % = 220), by its own parser; a history of results to use again |
| System Monitor | Memory, a CPU-busy estimate, tasks with their CPU share (and End task), PCI devices and the kernel log |
| Clock | An analog clock, a calendar, a stopwatch, a timer with presets and an alarm |
| Paint | Brush, line, rectangle, ellipse, text, flood fill, eraser, undo, a color mixer; saves to Files |
| Notes | Sticky notes: a list with search on the left, the note on the right; saved by itself as `note-N` files |
| Gem Miner | A game: dig out the rock without striking a hidden ruby. Three sizes, mouse or keyboard, best times |
| Ruby Run | A game: a string of rubies that grows with every gem it picks up and must not run into itself or the wall |
| Lodolite Games | Launcher for the seven deterministic game engines ported from ldlt-games: Chess, Checkers, Color Cube, Theseus, Rock Paper Scissors, Tic-Tac-Toe and Byte-Y-Mice |
| Weather | The weather of a place, fetched from wttr.in over RubyOS's own network card driver and TCP/IP stack, with pictures drawn in Ruby ([docs/NETWORK.md](docs/NETWORK.md)) |
| Wire | A packet inspector: every Ethernet frame the network stack sends or receives, live, with the time, the direction, the protocol and a line in words (“Who has 10.0.2.2? Tell 10.0.2.15”); a click shows the decoded headers, whether each checksum is right, and the bytes. Filters by protocol, port, address and direction ([docs/NETWORK.md](docs/NETWORK.md#watching-the-packets)) |
| Race | One Ruby file, run twice side by side: compiled into the kernel by Spinel, and the same text interpreted by Fluxpinel, with the time of each and how many times faster the compiled code was ([The race](#the-race)) |
| X-ray | What Spinel made of the running kernel: for every method the signature it inferred, the size of the machine code, the Ruby and the C it emitted ([docs/XRAY.md](docs/XRAY.md)) |
| Settings | Five wallpapers, six accent colors, 12 or 24-hour clock with or without seconds, the time zone |
| About | The version, what is Ruby and what is not, memory, credits, and a button that starts the tour |
| Welcome | In the start menu, not on the desktop: what RubyOS is, and the way into the tour |

**The first start.** Until you say otherwise, a Welcome window opens when the system starts and offers a
tour of about a minute. The tour is a short Ruby script (`apps/tour_script.rb`) run by a task of the
scheduler: it shows a plasma computed pixel by pixel, starts a tune in Music, types a program into Code
and runs it with F5, and asks the running kernel for its tasks at irb, with a caption at the bottom of the
screen that says what you see. Any key or click of yours ends it, and the windows it opened stay yours.
"Take the tour" and "Don’t show again" are remembered in the file `settings` (`welcome=no`); Welcome in
the start menu, or the button in About (or T there), starts the tour again. Opening any app closes a
Welcome window that came by itself.

Text copied in one app can be pasted in another (Ctrl+C, Ctrl+X, Ctrl+V): Code, Calculator, Terminal and
every text field share one clipboard.

Windows: drag a title bar to the left or right edge of the screen and the window takes that half,
to the top edge and it fills the screen; drag it away and it has its old size again. The strip at the
right end of the taskbar hides all windows, and shows them again.

| Key | |
|-----|---|
| Alt+Tab | the previous window; keep Alt down and press Tab again to go through all of them (Shift: backwards) |
| Ctrl+W | closes the window |
| the logo key, or Ctrl+Esc | the start menu: arrow keys, a letter, Enter, Esc |
| Ctrl+Alt+D | hides all windows, and shows them again |

**The desktop goes on while a program runs.** A program started with F5 in Code, with `run FILE` or
as a line at irb is a task of its own, and the timer takes the CPU from it every 10 to 20 ms: windows
repaint, the pointer moves, other apps work, and what the program prints appears while it runs. Two
programs can run at once (one per Code or Terminal window), and you can go on editing in Code. Lines
typed in a Terminal while its program runs are run after it.

**Ctrl+C stops a running program**, pressed in the window that started it. The program gets an
`Interrupt` (its `ensure` blocks run), and Code and the Terminal show it. When nothing is running there,
Ctrl+C copies in Code as before. `kill PID` in a Terminal and End task in System Monitor end a
program's task without asking it (`ps` lists them: `Code: hello.rb`, `run hello.rb`, `irb`).

Settings keeps its choices in the file `settings` and applies them at boot. A wallpaper other than the
default is painted by a background task, a few milliseconds at a time, so the desktop stays usable while it appears.

## The live prompt

Type `irb` in the Terminal. The compiled kernel and the interpreter are one image with one heap, so
a line you type works on the running kernel's objects:

```ruby
files["note"] = "from irb"           # Files and the shell's `cat note` see it
notify "hello"                       # a toast from the window manager
open_app "Clock"
def cmos(r) = (Port.outb(0x70, r); Port.inb(0x71).to_s(16))   # a driver, written at the prompt
spawn("count") { 3.times { |i| pause 1; puts "tick #{i}" } }  # a task for the compiled scheduler
spawn("busy") { loop { } }                                    # the timer takes the CPU from it; kill ends it
```

`exit` goes back to the shell. An exception, even from endless recursion, ends the line or the
task and not the system.

## Live apps

The apps of the table above are compiled into the kernel. An app can also be a file. Open
`scribble.rb` in Code (`edit scribble.rb` in the Terminal, or the Open button) and press **F5**:

```ruby
class Scribble < App
  def title = 'Scribble'
  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    @strokes.each { |stroke| draw_stroke(canvas, stroke) }
  end
  # ...
end
```

It opens as a window like any other: the compiled window manager moves and composes it, the compiled
`Canvas` draws its lines, and the interpreter runs the class, which did not exist when the kernel was
compiled. Change the file and press F5 again, and the open window goes on with the new code.
`install scribble.rb` in the Terminal puts it into the start menu and onto the desktop, where it
stays after a reboot. It is the contract of the compiled apps ([docs/APPS.md](docs/APPS.md)), so a file
that has grown up can be moved to `apps/` and compiled.

A **sketch** is shorter still: a file with only `def draw(canvas, time)`, like `orbits.rb`. F5 puts Code
on the left half of the screen and the sketch beside it, drawn about 30 times a second, and from then
on the drawing follows the text: stop typing for a moment and it changes. A mistake does not stop it.
The last version that worked keeps moving, and the error is shown in a strip under it and in Code.

How it works: `lib/live.rb` has a compiled `LiveApp` that owns the window and passes every event
on with `Fluxpinel.call(object, 'draw', [canvas])`, the interpreter's call into an object of a script. The
canvas is not copied on the way, because both sides live on one heap. Limits are [below](#limits).
## The race

RubyOS has the same Ruby in two forms: the kernel, which Spinel compiled ahead of time, and whatever
Fluxpinel interprets while the system runs. Race puts them side by side. Each scene is one file in
`apps/race/`. Spinel compiles it into the kernel with everything else, and the kernel also carries
the file's text (`apps/race/sources.rb`, written by `tools/race_sources.rb`) and gives it to the
interpreter. The window shows that text under the two pictures.

| Scene | What it measures |
|-------|------------------|
| Mandelbrot | Floating point in a `while` loop: a 192 × 120 picture, a little deeper into the set each time |
| Plasma | Integer arithmetic and Array lookups: four sine waves from a table, through a palette |
| Queens | Method calls and recursion, no picture: the 352 ways to place nine queens on a 9 × 9 board |

Both sides work in slices of a few milliseconds from the app's `tick`, so the desktop keeps
repainting and the other windows stay usable. Only the scene's own code is timed, with the timer
chip's counter, about a microsecond fine. Handing the pixels to the window is left out on both sides.
The ratio compares the interpreter's newest finished picture with the compiled picture of the same number.

What it showed here, on 2026-12-12, on an 8-core PC that was also running other builds. Each row is one
round read off the window; a second run gave ratios up to a third higher or lower, so take them as rough:

| Scene | Where | Compiled | Interpreted | Ratio |
|-------|-------|----------|-------------|-------|
| Mandelbrot | Browser (headless Chromium) | 1.59 ms | 358 ms | 224× |
| Plasma | Browser | 0.445 ms | 56.1 ms | 126× |
| Queens | Browser | 1.59 ms | 96.5 ms | 60× |
| Mandelbrot | PC kernel in QEMU | 25.5 ms | 3.43 s | 134× |
| Plasma | PC kernel in QEMU | 1.61 ms | 592 ms | 367× |
| Queens | PC kernel in QEMU | 5.87 ms | 687 ms | 117× |

QEMU emulated the processor here (no KVM), which makes everything slower and floating point most of
all, so the PC rows say little about a real PC: Race has not been run on real hardware.

The ratio depends on the scene and on the machine, which is the point of measuring it where it runs.
1, 2 and 3 choose the scene, Space pauses, R restarts, ↑ and ↓ scroll the source.

## What is Ruby and what isn't

About 22,000 lines of Ruby, plus generated font data. Under them are about 280 lines of C and assembly
on the PC (`kernel.c`, `boot.S`). The browser version has about 760 lines of C (`wasm/`) and 1,300 of
JavaScript (`web/`) instead, which play the hardware: screen, sound card, disk, network card.

| Files | What they do |
|-------|--------------|
| `lib/gfx.rb`, `lib/raster*.rb`, `lib/masks.rb`, `lib/font.rb` | Drawing and text: `Canvas` for the apps, the pixel loops in `Raster` |
| `lib/wm*.rb`, `lib/window.rb`, `lib/damage.rb` | The window manager and compositor |
| `lib/wallpaper.rb`, `lib/frost.rb` | The wallpaper and the frosted glass |
| `lib/wallpapers.rb`, `lib/wallpapers/`, `lib/preferences.rb`, `lib/wm_personal.rb` | The wallpapers of Settings and their painting task, the stored settings, what Settings changes on the desktop |
| `lib/screen.rb` | Which screen to draw on: the Bochs display interface, or the framebuffer the firmware set up |
| `lib/input.rb` | PS/2 keyboard and mouse drivers |
| `lib/usb/` | USB: the xHCI controller driver, hubs, keyboards and mice in the boot protocol ([below](#usb-keyboards-and-mice)) |
| `lib/sound_card.rb`, `lib/ac97.rb`, `lib/hd_audio.rb`, `lib/hda_link.rb`, `lib/hda_codec.rb`, `lib/synth.rb`, `lib/songs.rb` | Sound: what players need from a card and which card is used, the AC97 and Intel HD Audio drivers, synthesizer, songs |
| `lib/hw.rb`, `lib/sched.rb`, `os.rb` | PCI, the clock, the Fiber scheduler, interrupt controller and timer setup |
| `lib/timer.rb`, `lib/acpi.rb`, `lib/rtc.rb` | The timer: the processor's local APIC timer, measured against the ACPI PM timer, the HPET or the CMOS clock (found through the ACPI tables), with the old PIT as the fallback; `timer=pit`, `timer=pmtimer`, `timer=hpet` or `timer=rtc` on the kernel's command line picks one. The CMOS clock in BCD or binary, 12 or 24 hours |
| `lib/rtl8139.rb`, `lib/e1000.rb`, `lib/rtl8169.rb`, `lib/net/` | Network card drivers; Ethernet, ARP, IPv4, ICMP, UDP, TCP, DHCP, DNS, NTP and HTTP ([docs/NETWORK.md](docs/NETWORK.md)) |
| `lib/disk.rb`, `lib/ata.rb`, `lib/ahci.rb`, `lib/nvme.rb`, `lib/rubyfs.rb`, `lib/files.rb` | Disk drivers (IDE, SATA, NVMe) and the choice of disk, the on-disk format, and the files ([docs/DISK.md](docs/DISK.md)) |
| `lib/live.rb`, `apps/installed_apps.rb`, `apps/live_examples.rb` | Live apps and sketches: the bridge between a compiled window and an interpreted app, the apps the user installed, the two examples |
| `lib/xray_data.rb`, `lib/xray_pack.rb`, `tools/xray*` | What the build knows about the compiled kernel, for the X-ray app ([docs/XRAY.md](docs/XRAY.md)) |
| `apps/` | The apps |
| `apps/` | The apps; `apps/race/` has the scenes of Race, which are also handed to the interpreter as text |
| `apps/welcome.rb`, `apps/tour.rb`, `apps/tour_script.rb`, `apps/tour_demo.rb`, `lib/wm_caption.rb` | The Welcome window, the tour's words (`say`, `show`, `type`, `press`, `wait`), its steps, its plasma, and the caption |
| `kernel.c`, `boot.S` | Multiboot entry, 64-bit mode, demand paging, interrupt entry points, the Linux system calls the runtime makes, port and memory access for Ruby |
| `wasm/` | The WebAssembly port: the machine the drivers see in the browser (screen, clock, sound card, disk, network card), Fibers by JSPI ([below](#in-the-browser)) |

The C and assembly parts have to work before Ruby can allocate any memory. Ruby reaches the
hardware through small functions such as `hw_outb` and `hw_poke32`; drivers are Ruby on top.
[docs/APPS.md](docs/APPS.md) describes how to write an app.

## How it works

Spinel turns the Ruby into C. That C, Fluxpinel and Spinel's unmodified runtime are linked
statically with musl, as for a normal Linux program. The program then runs in ring 0, where the
`syscall` instructions musl makes land in `kernel.c` instead of in Linux.

- Spinel's garbage collector reserves 17 GB of address space and uses only a little of it, so
  `kernel.c` hands out physical pages on first access.
- A stack overflow hits a guard page. `kernel.c` delivers that as the `SIGSEGV` the runtime
  expects, and the runtime raises `SystemStackError`.
- Interpreted programs are preempted without a line of assembly, through the interpreter's own
  `trap`. The timer interrupt in `kernel.c` delivers `SIGALRM` a hundred times a second (two lines of
  C); everything else is Ruby. Fluxpinel runs the trap's block between two steps of the program,
  where the interpreter is at rest, and the block asks the scheduler (`lib/sched.rb`): a program
  that was asked to stop gets `Interrupt` there, and one whose time slice is over calls
  `Fiber.yield`, as if the program had written it itself. So a context switch saves no registers:
  it is the Fiber switch every task uses, made at a place the interpreter chose. Each program runs
  in a Fiber of its own (`lib/program.rb`), and what it prints goes to the app that started it.
  Two things are taken from Spinel's runtime by name (`ffi_func`, no C): leaving the "inside a
  trap" state while the Fiber waits, so that the other tasks get their alarms, and a deep stack
  for a program's Fiber.
- The screen is set to 1280 × 720 through the Bochs display interface, which QEMU's standard VGA and
  VirtualBox's VBoxVGA and VMSVGA cards all have; the driver finds the card by its PCI class. Without
  that interface (a real PC) RubyOS draws on the framebuffer the firmware set up, which GRUB passes on:
  the desktop sits in the middle of a larger mode, black around it (`lib/screen.rb`). Ruby draws into an
  Integer array and copies the changed rectangles to video memory. What is hidden behind a window
  is not drawn, and the mouse pointer is drawn straight onto the screen, so moving it draws nothing else.

## Build and run

You need Linux on x86-64 with git, make, gcc, Ruby 3.4 or later, musl's gcc wrapper (`musl-gcc`), and
QEMU or Docker to run the result. On Debian or Ubuntu:

```sh
sudo apt-get install git make gcc ruby musl-tools qemu-system-x86
```

That is what the project's CI builds with, on Ubuntu 24.04. Other distributions have the same tools
under other package names (`musl` on Arch, `musl-gcc` on Fedora); they have not been tried.

```sh
./setup.sh    # once: fetches and builds Spinel and Fluxpinel at a fixed commit in vendor/
./build.sh
./run.sh
```

With QEMU installed, `run.sh` opens a window (click into it to capture the mouse, Ctrl+Alt+G
releases it) with sound. Without, it runs QEMU in Docker and serves the screen over VNC on
127.0.0.1:5900, without sound. By hand:

```sh
qemu-system-x86_64 -m 512 -kernel build/rubyos.elf -vga std -audiodev sdl,id=snd -device AC97,audiodev=snd
```

`run.sh` and `drive.sh` attach `build/disk.img`, a 16 MB disk that they create blank and RubyOS
formats on first boot; your files stay on it. By hand, add `-drive file=build/disk.img,format=raw,if=ide`.
`RUBYOS_DISK=none ./run.sh` boots without one. `tools/rubyfs.rb build/disk.img ls` lists the files
from the host (also `cat`, `put`, `rm`).

### Without building: the CD image

Every build of `main` also publishes a bootable CD image (about 25 MB), on which GRUB starts the same kernel:

```sh
curl -LO https://largo.github.io/rubyos/rubyos.iso
qemu-system-x86_64 -m 512 -cdrom rubyos.iso -vga std -audiodev sdl,id=snd -device AC97,audiodev=snd \
  -netdev user,id=net -device rtl8139,netdev=net
```

`tools/make-iso.sh` makes it from `build/rubyos.elf` (it needs `grub-pc-bin`, `grub-efi-amd64-bin`,
`grub-common`, `xorriso` and `mtools`). The image boots by BIOS and by UEFI, from a CD or written as it is
to a USB stick (`dd if=rubyos.iso of=/dev/sdX bs=4M`). GRUB hands the kernel the firmware's framebuffer
where there is no Bochs display interface (`lib/screen.rb`). It is tested in QEMU (BIOS and UEFI) and
VirtualBox, not yet on a real PC. `tools/qemu-pc.sh` boots it in QEMU on machines that look like a PC.

### In VirtualBox

```sh
tools/virtualbox.sh rubyos.iso    # or without an argument: build/rubyos.iso
```

makes a VM called RubyOS with the hardware RubyOS has drivers for and starts it; run it again to
start it once more, with your files still on its disk. To set a VM up by hand instead:

| Setting | Choose | Why |
|---------|--------|-----|
| Type, version | Other, Other/Unknown (64-bit) | |
| Memory | 512 MB | |
| Graphics controller | VMSVGA or VBoxVGA | VBoxSVGA has not been tried |
| Network adapter | Intel PRO/1000 MT Desktop (82540EM), NAT | RubyOS has no driver for the PCnet card VirtualBox picks for "Other" |
| Hard disk | on a SATA (AHCI) controller; IDE and NVMe work too | |
| CD | `rubyos.iso`, on the SATA (or IDE) controller | |
| Audio | ICH AC97 | Intel HD Audio plays too |
| EFI | off or on | `RUBYOS_VM_FIRMWARE=efi tools/virtualbox.sh` makes a VM that boots by UEFI |

Tested with VirtualBox 7.2 on Linux, headless: the desktop, keyboard, sound (VirtualBox played the
driver's buffers), the e1000 network with DHCP, and files kept on the disk across a reboot. The mouse
is a PS/2 mouse; VirtualBox's mouse integration does not apply to it, so click into the window to use
it (the host key, right Ctrl, releases it). Moving it has not been tested in VirtualBox.

QEMU emulates the CPU unless you add `-accel kvm` on Linux, which is much faster. Emulated, the
desktop takes from half a minute to a minute to appear.

`drive.sh` boots, clicks, types and saves screenshots, for testing:

```sh
docker build -t rubyos-qemu - < Dockerfile
docker run --rm -e BOOT_WAIT=40 -v "$PWD:/os" rubyos-qemu sh /os/drive.sh shot "!dclick 66 138" "!sendkey f5"
```

`patches/` has a small fix for Fluxpinel's single-threaded build (`THREADS=0`). It is merged upstream
([matz/spinel#14615](https://github.com/matz/spinel/pull/14615)), after the commit that `setup.sh` uses.

### USB keyboards and mice

PCs without PS/2 ports have their keyboard and mouse on USB. `lib/usb/` drives the xHCI controller
every PC since about 2012 has (all of them, on any PCI bus): it takes the controller from the
firmware, resets it, sets up the devices on its ports and behind USB 2 and USB 1.1 hubs, and asks
keyboards and mice for their boot-protocol reports, polled with the rest of the input. Key presses
become the scancodes a PS/2 keyboard sends (with key repeat, which USB keyboards leave to the
computer), movements go to the same `Mouse`. Devices may be plugged in and out while RubyOS runs.
Without an xHCI controller nothing changes; the older EHCI and OHCI controllers of PCs from before
2012 are not driven, so there only a PS/2 keyboard, or the firmware's USB legacy emulation, works.
The serial log says what was found (`usb: port 5: keyboard`) and when each device first reported.

Tried in QEMU (`-machine q35,i8042=off -device qemu-xhci -device usb-kbd -device usb-mouse`, also
with `nec-usb-xhci`, behind `-device usb-hub`, and with devices added and removed at run time) and
in VirtualBox 7.2 (`--usbxhci on --keyboard usb --mouse usb`: typing; the mouse was found, moving it
was not tried). Not yet on a real PC. `ruby test/usb_test.rb` tests the scancodes and the rings on the host.

## On a real PC

RubyOS has drivers for the hardware of a PC from the last ten years or so, and the CD image boots on
one by BIOS or by UEFI. **None of it has been tried on a real PC yet**: everything below was tested in
QEMU and VirtualBox only. If you try it, your report is what tells whether it works.

**Your disks are safe.** RubyOS writes only to a disk that is blank in its first 128 KB or that already
holds RubyOS's own format. A disk with anything else on it (Windows, Linux, a partition table) is
left untouched, read but never written: the log says "Unknown disk left untouched", and your files
then stay in memory until you switch off. RubyOS installs nothing; it runs from the stick. Only
`files.format_disk('MODEL')` typed at `irb`, with the disk's model spelled out, erases such a disk
(see docs/DISK.md); don't do that to a disk you want to keep.

**Write the image to a USB stick** (everything on the stick is lost):

- Linux: find the stick with `lsblk`, then `sudo dd if=rubyos.iso of=/dev/sdX bs=4M conv=fsync`
  (`/dev/sdX` is the whole stick, not a partition such as `/dev/sdX1`).
- macOS: find it with `diskutil list`, then `diskutil unmountDisk /dev/diskN` and
  `sudo dd if=rubyos.iso of=/dev/rdiskN bs=4m`.
- Windows: [Rufus](https://rufus.ie/) in **DD image mode** (it asks when you pick the ISO; ISO mode
  does not work), or [balenaEtcher](https://etcher.balena.io/).

**Boot from it.** Switch **Secure Boot off** in the firmware setup: RubyOS's GRUB is not signed.
Then pick the stick in the boot menu (often F12, F11, F8 or Esc right after switching on). Both UEFI
and legacy BIOS (CSM) work; with UEFI the desktop uses the screen the firmware set up, centred with
black around it on a larger screen. Under a legacy BIOS the firmware may only offer 640 × 480, and the
desktop shrinks to that.

| Part | Drivers | Not there |
|------|---------|-----------|
| Screen | The framebuffer the firmware (UEFI GOP or VESA BIOS) set up, 32 bits a pixel | No graphics card driver: the resolution is the firmware's, and without a framebuffer the screen stays dark |
| Keyboard, mouse | PS/2; USB keyboards and mice on an xHCI controller, also behind USB 2 and USB 1.1 hubs | EHCI/OHCI-only PCs (before about 2012), touchpads on I2C, keyboards outside the boot protocol; US layout only |
| Disk | IDE, SATA (AHCI) and NVMe | Intel RST/RAID or VMD mode hides the disks: set the firmware to AHCI |
| Network | Realtek RTL8139 and RTL8111/8168 (untested); Intel e1000, 82574L, 82576, I210/I211 and I217/I218/I219 (the last ones untested); wired, plain HTTP | Wi-Fi, Intel I225/I226, Realtek RTL8125 |
| Sound | AC97, Intel HD Audio (analog outputs) | Controllers that need a DSP (many laptops since 2015), speaker amplifiers on a codec GPIO |
| Timer | The processor's local APIC timer, measured against the ACPI PM timer, the HPET or the CMOS clock; the old PIT where it has none | |
| Memory | Up to 1 GB is used, from the firmware's memory map | |

Without a driver for a part, RubyOS still starts: files stay in memory, there is no network, Music
shows "No sound card".

**Tell us how it went**: open an issue on GitHub with the PC's make and model and a photo of the
screen (most PCs have no serial port for the log). If it gets as far as the desktop, the Terminal's
`ifconfig` and System Monitor's device list say what was found. If it stops before, a photo of
whatever is on the screen helps.

What was tried, in emulators only: `tools/pc-check-qemu.sh` boots the image by UEFI on QEMU's q35
machine with no PS/2 controller, a USB keyboard and mouse behind a USB hub, the firmware's
framebuffer (ramfb at 800 × 600, QXL at 1280 × 720), a SATA or an NVMe disk, Intel HD Audio and an
Intel 82574L, and checks typing, clicking and dragging a window, files across a reboot, DHCP and
`curl`, Music in a recording, and the timer against the clock. `tools/pc-check-vbox.sh` does most of
that in VirtualBox by BIOS and by UEFI (with HD Audio, USB input, SATA or NVMe), and
`tools/qemu-pc.sh` tries the boot on more kinds of machine. With virtio-gpu under UEFI there is no
framebuffer at all (its firmware driver has none), and the screen stays dark while the rest runs;
a real graphics card's firmware normally gives one.

## In the browser

Two ways, both at [largo.github.io/rubyos](https://largo.github.io/rubyos/).

### Compiled to WebAssembly

[wasm/](wasm/) is a second port of RubyOS: the same `os.rb`, `lib/` and `apps/`, compiled by Spinel to C
and by Emscripten to WebAssembly instead of x86-64. Nothing is emulated, so the desktop is there about a
second after the download, and apps open at once.

`wasm/web.c` takes the place of `kernel.c` and `boot.S`. It is the machine the Ruby drivers talk to: a
screen in memory, the hardware clock, the timer chip, a sound card, a hard disk, a network card, and "nothing there" for
every other I/O port.

| What a kernel needs | On the PC | In the browser |
|---------------------|-----------|----------------|
| Fibers (every task is one) | Spinel switches stacks in assembly | each Fiber is a stack the engine suspends, by JSPI (`wasm/fiber_jspi.c`) |
| 64-bit Integers (pixels are 0xAARRGGBB) | x86-64 | 64-bit WebAssembly memory |
| Waiting for the next interrupt | `hlt` | the kernel runs in a worker and sleeps with `Atomics.wait` |
| Screen and input | the VGA card, PS/2 | the page shares the worker's memory, draws from it and writes events into HostLink's ring |
| Sound | QEMU's AC97 card | `wasm/sound.c` is an AC97 card as far as `lib/ac97.rb` uses one; the page plays its buffers with WebAudio (`web/sound.js`) |
| Files | an IDE disk (`build/disk.img`) | `wasm/disk.c` is an IDE disk as far as `lib/ata.rb` uses one; the page keeps its sectors in the browser's storage (`web/disk.js`) |
| Network | QEMU's RTL8139 card and its user network | `wasm/net.c` is an RTL8139 card as far as `lib/rtl8139.rb` uses one; the page is the router at the other end of the cable (`web/net.js`): it answers ARP, DHCP and pings, passes DNS on, and makes the HTTP requests again with `fetch` |
| Time slices and Ctrl+C for a running program | the timer interrupt | the page sets a flag in the shared memory a hundred times a second (less often in a tab in the background, where browsers slow timers down) |
| Deep recursion | a guard page, then SystemStackError | the interpreter runs on a JSPI stack of its own, whose overflow the caller survives |

Under the screen, "Paste from my clipboard" puts your clipboard's text into RubyOS's clipboard and
pastes it into the app in front, and "Full screen" does what it says. What you copy in a RubyOS app
(Ctrl+C in Code, Notes, Calculator or a text field) goes to your computer's clipboard too. A touch screen
works as the mouse.
The page address takes `?disk=new` to start over with a blank disk.

#### Share links

A link to the page can carry a Ruby program and name an app to open:

```
https://largo.github.io/rubyos/?app=Music#code=cHV0cyAxICsgMQ&name=sum.rb
```

- `app` opens an app when the desktop is up. Case, spaces and dashes do not matter: `system-monitor`,
  `System%20Monitor`.
- `code` is a program, as Base64 of its UTF-8 bytes (the URL-safe alphabet without padding; plain Base64
  is read too). It opens in Code, under `name` or as `shared.rb`. `app` and `code` may each be in the
  query or after the `#`; Share puts the program after the `#`, which browsers do not send to the server.
- In Code, the **Share** button or **F8** copies such a link for the text in the editor, saved or not.
  The link is built in Ruby (`apps/share_link.rb`, `lib/base64url.rb`) and reaches your clipboard the
  way every copy does. If the browser refuses the clipboard, the page puts the link in the address bar and says so.
- To make one outside RubyOS:
  `ruby -rbase64 -e 'puts "https://largo.github.io/rubyos/#code=" + Base64.urlsafe_encode64(File.read("sum.rb"), padding: false)'`

A link is someone else's program, and your files are on a disk that stays. So a program from a link is
**never run by the link**: it is shown, and runs when you press F5. It is **not saved** either, and it
cannot replace a file: when a file of its name exists with another text, it opens as `sum2.rb`, and
nothing is written until you press Ctrl+S (or edit it and then close the window, which saves as Code
always does). Its name is reduced to letters, digits, `.`, `_` and `-`.

The page tells RubyOS its address through HostLink once the desktop is up, and again when the part after
`#` changes, so a second link pasted into the same tab opens too. The address is parsed in Ruby.
`web/index.html` also has Open Graph tags, so a post that links to the page shows a title and the screenshot.

Limits: a link Share makes is at most 16 KB (about 12 KB of program), the size of the copy channel, and
an address of more than 48 KB is refused on arrival; messengers may cut links long before that. The
program is not compressed. Characters RubyOS's font lacks draw as `?` in Code, but the bytes are kept
and shared on unchanged. On the PC there is no page and so no address: Share says that it needs the browser.
The share-link part of `pc.html` (the emulated PC) uses the same code but has not been tried.
The tests are `ruby test/share_link_test.rb` and `node test/share_links.js build-wasm/site`.

It needs a browser with JSPI and 64-bit WebAssembly memory. Chrome has both since version 137. Firefox
works too: [It's FOSS](https://itsfoss.com/rubyos) ran it in Firefox 162. The page tells you when your
browser lacks one of them. Only Chrome is tested by this project; Safari has not been tried.
`wasm/build.sh` builds it with Emscripten 4; then `python3 web/serve.py build-wasm/site 8000`.

### The PC kernel in an emulator

`pc.html` runs the x86-64 kernel itself in [QEMU Wasm](https://github.com/ktock/qemu-wasm), QEMU compiled
to WebAssembly. Every x86 instruction is translated inside the browser, so it is many times slower: the
desktop takes about half a minute to appear.

QEMU Wasm has no display, so the page reads the screen straight from the emulated machine's video
memory. It finds it by a marker that `lib/host_link.rb` writes after the visible screen. Keys and the
mouse go the other way through a ring buffer in the same place, which the window manager polls; QEMU's
monitor and serial port proved slow to pass input on in WebAssembly. Sound and the network are off.

The `Pages` GitHub workflow builds both, QEMU Wasm (`web/build-qemu.sh`, cached) included, puts the
pages together (`web/assemble.sh`), boots the WebAssembly port in a headless browser
(`test/browser_smoke.js`), and publishes them. The pages need the headers
`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`, which
`web/serve.py` sends. On GitHub Pages, which can't set headers, `coi-serviceworker.js` adds them.

## Limits

- Everything runs in ring 0, with no protection between tasks.
- Only interpreted Ruby is preempted (F5 in Code, `run FILE`, irb lines, irb's `spawn`). Compiled
  code is cooperative: the apps, the window manager and a `sched.spawn` block run until they call
  `Fiber.yield`, and one that loops forever freezes the system for good.
- An interpreted program loses the CPU only between two steps of the interpreter and only on its
  task's own Fiber. Inside a Fiber or an external Enumerator (`next`) that the program made itself
  it keeps the CPU. The desktop then stands still as it used to; after half a second Ctrl+C stops
  the program from anywhere, and after two seconds a note on the screen says so. Inside one long
  built-in call (a huge `sort`, `fetch` waiting for a server that is slow) nothing reaches it.
- A program runs between two frames of the desktop, not inside one, but it can be interrupted in
  the middle of a block it passed to compiled code (`wm.windows.each { ... }`): the desktop may
  change that list before the block goes on. There are no locks around the kernel's objects.
- A running program takes all the CPU the desktop leaves, and the desktop gets one frame per
  round of time slices, so it is less smooth than when idle, and less so with every program that
  runs. The programs share the CPU in turn; there are no priorities.
- Ctrl+C goes to the window in front. A program whose window is not in front is stopped by
  bringing that window forward first, or with `kill`. A killed program is dropped where it
  stands: its `ensure` blocks do not run, and a killed irb line costs the session its variables.
  A program that rescues `Interrupt` (or `Exception`) inside its loop needs one Ctrl+C per rescue.
- Integers are 64-bit: the kernel is compiled to raise on overflow, and that applies at the prompt
  too (`2 ** 100` raises `RangeError`).
- Ruby libraries that need C, such as `set`, `json` and `date`, do not load at the prompt, because
  this build of Fluxpinel has no FFI.
- You cannot replace a compiled method from the prompt: compiled code calls it directly.
- Live apps are interpreted: some hundred drawing calls per frame are fine, a loop over every pixel
  is not. While a method of one runs, nothing else does; Ctrl+C stops it after half a second. Their
  file is evaluated inside `module Live`, because a script cannot derive from a compiled class: the
  class line must read `class Name < App`, and of the kernel's constants only `Theme`'s colors and `Gfx`'s
  fonts are there. F5 makes a new object, so what the app held is gone. An installed app whose file
  no longer loads is left out of the start menu; its name there changes only at `install` or at boot.
- Windows are drawn whole while they are dragged or resized: under CPU emulation that is some
  tens of milliseconds a step for a large window. A full-screen redraw takes about 0.1 s.
- Files are kept on a disk (`build/disk.img`; IDE, SATA or NVMe) in RubyOS's own format; all of them
  are held in memory too. No directories, at most 128 files and 64 MB. A change reaches the disk
  a moment after it is made: `reboot` and Restart wait for that, switching QEMU off does not.
  Without a disk, files are lost on reboot. In the browser the disk is kept in that browser's storage
  for the page: another browser, a private window or cleared site data starts with a blank one, and
  two tabs open at once overwrite each other's disk. More in [docs/DISK.md](docs/DISK.md).
- The network speaks plain HTTP only: there is no TLS, so no HTTPS. It is IPv4 only, opens
  connections but accepts none, and its cards (RTL8139, Intel e1000/e1000e/igb) were only tried in QEMU and VirtualBox; the Intel I21x and Realtek RTL8111 drivers are untested. In the browser
  the page makes the HTTP requests for RubyOS, so only servers that allow other sites' pages to read
  them (CORS) answer, and `ntp` gets the time of your own computer. Wire and `tcpdump` see only the
  frames that pass while they are open (the newest 256), and in the browser those are the frames
  between RubyOS and the page, not what leaves your computer. More in
  [docs/NETWORK.md](docs/NETWORK.md).
- Race compares Spinel with Fluxpinel only: there is no CRuby in RubyOS to race against. Its interpreted
  side includes the few microseconds it takes to hand each slice to the interpreter. The compiled side
  makes at most one picture per frame of the desktop, however fast it is; the time shown is that of the
  picture itself. The source under the pictures cannot be edited there. While Race is open and not
  paused it uses up to about 30 ms of every frame, so the rest of the desktop is slower.
- The tour types its keys straight into the apps it opened, at a fixed pace by the clock: it does not
  check what the apps answered, and its irb and F5 steps hold the desktop for a moment like any
  interpreted code. It fetches nothing from the network. Without a disk (or in a private browser window)
  "Don’t show again" lasts until the reboot. In the browser the tune is heard because the click or key
  that started the tour also unlocked the page's sound; the plasma draws coarser cells on a slow machine.
- The timer and the alarm show a notification and make no sound.
- The volume slider sets the AC97 master volume register with a curve tuned for QEMU, which scales
  the sound linearly; a real codec takes 1.5 dB per step and will sound quieter at the low end. On
  HD Audio it sets the DAC's amplifier, in even steps up to 0 dB.
- The HD Audio driver has been tried in QEMU (`intel-hda` and `ich9-intel-hda` with `hda-duplex`,
  `hda-output`, `hda-micro`) and VirtualBox (its SigmaTel codec), not on a real PC. It plays on every
  output pin at once (speakers do not go quiet when headphones are plugged in), finds controllers
  behind PCI bridges, and skips HDMI-only controllers; laptops whose speaker amplifier hangs on a
  codec GPIO pin, or controllers that only work through a DSP, stay silent.
- System Monitor's CPU share per task counts 10 ms timer ticks, so short steps are under-counted, and
  all windows are one task (`desktop`).
- Code's bracket matching and auto-closing do not know strings from code, and its highlighter follows
  heredocs, `=begin` and open quotes across lines but not `%w[...]`, `%q(...)` or multi-line regexps.
- Settings has no light theme: the apps take their colors from constants in `Theme`. Red stays where it
  means something other than the accent: errors, and Ruby files in Files.
- The hardware clock is taken as UTC and the time zone is a fixed offset, without daylight saving time.
- In the browser's WebAssembly port, interpreted Ruby can nest about 600 calls deep before SystemStackError,
  and compiled code that recurses without end stops the kernel: reload the page.
- X-ray lists RubyOS's own methods, not Spinel's built-in classes or the interpreter. Its sizes are measured
  before linking, about half of the signatures have an `untyped` in them, and its data adds about 1 MB
  to the kernel. More in [docs/XRAY.md](docs/XRAY.md).
- It has only been run in QEMU, VirtualBox and the browser, not on a real machine ([On a real PC](#on-a-real-pc)).
- On a firmware framebuffer smaller than 1280 × 720 the desktop shrinks to the screen (1024 × 768 gives
  1024 × 720) and windows that need more room are cut off. Framebuffers of other than 32 bits a pixel are
  not used.

## License

MIT. The DejaVu fonts in `lib/font_data.rb` are under their own license, in `fonts/LICENSE-DejaVu`.
