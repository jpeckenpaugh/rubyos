# Writing RubyOS apps

Everything on screen is drawn by Ruby: `lib/gfx.rb` (canvas, fonts, theme),
`lib/wm.rb` (windows, taskbar, start menu), `lib/app.rb` (the app contract).
`Canvas` takes any number and hands Integers to `Raster` (`lib/raster*.rb`),
which has the pixel loops.
Spinel compiles all of it, with `os.rb`, into one C file that becomes the kernel.

## Rules

1. **Ruby first.** Write apps, drivers and file formats in Ruby. Add C to
   `kernel.c` only for a single CPU instruction or a memory access Ruby can't
   express, and keep it to a few lines (see `hw_poke32`, `hw_dma`).
2. **Readable Ruby.** Descriptive names (`cursor_line`, not `cl`), small
   methods, a comment where the why isn't obvious. `rubocop` must report no
   offenses; don't relax `.rubocop.yml` to get there.
3. **Spinel's subset.** No `eval`, `define_method`, `method_missing`,
   `instance_variable_get`, refinements or `ObjectSpace`. Keep a variable to
   one type (Integer *or* nil, not both, in hot code). Integers are 64-bit and
   raise on overflow. Use `while` loops in per-pixel code: a block per pixel
   is fine for 10,000 pixels, too slow for a million.
   Make the numbers that index or fill a pixel array Integers (`to_i`) before
   the loop: with a number of unknown type, Spinel works on a *copy* of the
   array and the writes are lost. The build stops when that happens
   (`tools/check_array_copies.rb`).
4. **One app per file** in `apps/`, registered in `apps/registry.rb`
   (`NAMES` and `make`). Each new file is `require_relative`d from
   `os.rb`. Avoid editing the other `lib/` files; if you need a helper there,
   add it, keep it general and mention it in your summary.

## The app contract (`lib/app.rb`)

```ruby
class Notes < App
  def title = 'Notes'          # window title and taskbar label
  def icon_glyph = '✎'          # one or two characters for the desktop icon
  def icon_color = 0xFF3B82F6   # icon tile color, 0xAARRGGBB
  def initial_size = [520, 360] # client area, without the 34 px title bar

  def initialize
    super
    @text = +''
  end

  def draw(canvas)              # repaint everything; canvas is the client area, (0, 0) at its top left
    canvas.clear(Theme::WINDOW)
    canvas.text(16, 16, @text, Theme::TEXT)
  end

  def key(event)                # event.name ('a', 'enter', 'f5', 'up'...), .char, .shift, .ctrl, .alt
    @text << event.char if event.char
    invalidate                  # ask for draw on the next frame
  end
end
```

- `draw(canvas)` runs only after `invalidate`. Window size: `width`, `height`.
- `mouse(event)`: `event.kind` is `down`, `up`, `drag`, `move` or `wheel`;
  `event.x`, `event.y` are client coordinates; `event.clicks` is 2 on a
  double click; `event.wheel` is -1 for up (away from the user) and 1 for down.
  Drags keep coming while the button is held. When the pointer leaves the
  client area, the app gets one last `move` with `x` and `y` both -1: clear
  the hover highlight there (an app that looks up what is under `x`, `y`
  finds nothing and needs no special case).
- `tick` runs every frame (about 30–60 per second under QEMU); for animation, check
  `Port.ticks` (100 per second) and call `invalidate` when something changed.
- `resized(width, height)`, `closed`, `open_file(name)` (when opened with a file).
- `title` may change while the app runs (a file name, a `*` for unsaved): the
  window manager compares it every frame and redraws the title bar and the
  taskbar button, without `invalidate`.
- `write(text)` gets what `puts` prints while `RubyOS.stdout_sink == self`.
- Alt+Tab, Ctrl+W, Ctrl+Alt+D, the logo key and Ctrl+Esc go to the window
  manager, and so does every key while the start menu is open; every other
  key goes to the focused app.

What users expect of every app:

- **Any size.** A window can be made as small as 200 × 120. Lay out from
  `width` and `height`; drop the least important parts when there is no room
  (Files drops the sidebar's labels, then the preview, then the search box)
  and cut text with `UI.text_fit` instead of letting it run over its neighbor.
- **Hover goes away.** A `move` outside your buttons must clear the hover
  state, or a button stays lit. The apps also clear it on a mouse event of
  kind `leave`, for a window manager that sends one when the pointer leaves
  the window.
- **Keys.** Every action needs a key; show the keys in a hint or in `help`.
  Ctrl+C, Ctrl+X and Ctrl+V use `Clipboard`. The control that has the
  keyboard gets the blue ring (`UI::FOCUS`, `UI.focus_ring`).
- **Cheap frames.** Draw what changed: Terminal and Code draw only the
  cursor's line for a blink, Music and Paint keep the parts that stay in a
  backdrop Canvas.

## The system

- `RubyOS.launch('Notes')`, `RubyOS.open_file('Code', 'hello.rb')`
- `RubyOS.wm.notify('Saved')` shows a toast.
- `RubyOS.wm.show_caption(heading, text, hint)` and `hide_caption`: a panel above the taskbar, over the
  windows, with two lines of text (`lib/wm_caption.rb`). The tour speaks with it. `Tour.start` starts the
  tour, `Tour.running?` asks; to change what it shows, edit `apps/tour_script.rb`, which is written with
  the methods of `Tour` in `apps/tour.rb` (`say`, `show`, `type`, `press`, `wait`, `close`).
- `RubyOS.files`: the files, by name. `[]`, `read`, `[]=`, `names`, `exist?`, `delete`. They are in
  memory, and a change is written to the disk a moment later, if there is one: `persistent?`,
  `storage` (a few words for a status bar), `unsaved?` ([DISK.md](DISK.md)).
- `RubyOS.reboot` saves what is not on the disk yet, then resets the machine.
- `RubyOS.sched.spawn('name') { ... Fiber.yield ... }`: a cooperative task.
  Everything shares one CPU: a long loop in `tick` or in such a task freezes the desktop.
  Only interpreted tasks are preempted (`Program`, below).
- `Clock.hour`, `Clock.minute`, `Clock.year`, `Clock.date` etc. are local time: the hardware
  clock (UTC) plus `Clock.offset` minutes, which Settings sets. `Clock.label` is the time as the
  taskbar shows it (12 or 24 hours, with or without seconds). `Port.ticks` counts 10 ms.
- `Preferences` (`lib/preferences.rb`) holds what Settings stores in the file `settings`
  (`key=value` lines) and applies it at boot.
- `RubyOS.wm.wallpaper = canvas` replaces the desktop background (a Canvas of the screen's size).
  `Wallpapers.choose(name)` paints one of `Wallpapers::NAMES` in a background task. To add a
  wallpaper, subclass `WallpaperDesign` in `lib/wallpapers/` (it paints one row per call, so the
  task can stop after any row) and add it to `Wallpapers::NAMES` and `Wallpapers.design`.
- `Dice.new(seed)` (`lib/dice.rb`): repeatable random numbers, `roll(limit)` and `between(low, high)`.
- Hardware: `Port.inb/outb/inw/outw/inl/outl`, `Port.peek32/poke32(address)`,
  `PCI.find(vendor, device)` → device number (`bus << 8 | slot << 3 | function`, on any bus) or -1,
  `PCI.find_any(vendor, ids, class)`, `PCI.all_of(class_code)` (such as `0x010802`, NVMe) and
  `PCI.all_of_subclass(0x0403)` → every match, `PCI.bar(device, n)`, `PCI.memory_region(device, n)`
  (64-bit, 0 for I/O), `PCI.enable(device)` (bus mastering), `PCI.enable_polled(device)` (and its
  interrupt off), `HW.hw_dma(bytes)` → physically contiguous memory below 1 GB (16 MB in total, never
  given back), `HW.hw_map(phys, bytes)` for MMIO. `HW.hw_peek8/poke8/peek16/poke16/peek32/poke32`
  access memory by address. Every wait on hardware needs a limit in `HW.hw_ticks` (100 a second), and
  a missing device reads all ones.
- The network ([NETWORK.md](NETWORK.md)): `RubyOS.net.up?`, `RubyOS.net.start(HttpRequest.new(RubyOS.net, url))`,
  then `done?`, `failed?`, `error`, `status` and `body` in `tick`. Plain HTTP only.
  `RubyOS.net.capture` is the packet tap that Wire and `tcpdump` read: `watch`, `after(number)`, `unwatch`.
- `Fluxpinel.eval(source)` runs Ruby source in the interpreter and returns the
  value; an error in it raises in the caller (rescue `StandardError`). Set
  `RubyOS.stdout_sink = self` first and call `RubyOS.wm.drain_stdout` after it
  to receive the output. The interpreter sees the compiled classes
  (`RubyOS`, `Canvas`, `Port`...).
- `Fluxpinel.call(object, 'name', [arguments])` calls a method of an object the interpreter made
  (the value of an `eval`), `nil` for no arguments. This is how a live app gets its events (below).
- `Program.new(name, source, self).start` (`lib/program.rb`) runs a program the user wrote
  as a task of its own: the timer takes the CPU from it every hundredth of a second or two, so
  the desktop and your app go on. Use it for anything that may loop. What the program prints
  reaches your `write(text)` while it runs, whatever `RubyOS.stdout_sink` is. In `tick`, ask
  `program.done?`; then `program.state` is `Program::FINISHED` (`program.value` is the
  inspected result), `STOPPED` (by `program.stop`, which is what Ctrl+C should call: the
  program gets `Interrupt`), `FAILED` (`error_class`, `error_message`) or `KILLED` (its task
  was ended). `program.ticks` is how long it ran. Call `program.stop` in `closed`.
  `IrbLine.new(session, line, self).start` is the same for one line of an irb session
  (`reply`, `session_closed`). Code and the Terminal show both in use.
- `Fluxpinel.run(source)` is the older way: `eval` inside your own step, so the desktop
  stands still until it returns. Ctrl+C stops it, and `Interrupt` (not a `StandardError`) is
  raised in the caller. `Fluxpinel.run_line(session, line)` is the same for an irb session; the
  reply then satisfies `Fluxpinel.stopped?(reply)`. `RubyOS.wm.announce(text)` paints a message at
  once, for code that holds the CPU and so gets no frame.
- In an interpreted task, compiled code that has to wait may call `Fiber.yield` in a loop
  (`RubyOS.sched.in_interpreted_task?` says whether it is in one; `Network#wait_for` does this).

## Live apps (`lib/live.rb`)

An app does not have to be compiled into the kernel. Open a file with a class derived from `App`
in Code and press **F5**: the interpreter evaluates the file and the class gets a real window. The
window manager, the compositor and `Canvas` stay compiled; `LiveApp`, a compiled `App`, owns the
window and passes `draw`, `key`, `mouse`, `tick`, `resized`, `closed` and `open_file` on to the
interpreter's object with `Fluxpinel.call(object, 'method', [arguments])`. Both sides share one heap, so
the `canvas` the app draws on is the window's own, not a copy. The `Notes` example above runs
this way unchanged, and `scribble.rb` on a new disk is one to try.

- **F5 again** changes the window that Code opened: it goes on with a new object of the changed class
  (what the old object held in its instance variables is gone). `run FILE` in the Terminal opens a live
  app too.
- **`install FILE`** in the Terminal puts the app into the start menu and onto the desktop, with the
  `icon_glyph` and `icon_color` of its class and its title as the name (up to a dash, so
  "Scribble — 3 strokes" is Scribble); `uninstall FILE` takes it out. The file names are kept in
  the file `installed-apps`, and the file of an app is read again each time the app is started.
- **Errors.** An exception in a method of the app stops the app, not the desktop: the window shows
  the error and its line, and so does Code's output pane. A new version that fails before it has drawn
  once gives the window back to the version before, with the error in a strip at the bottom.
  Ctrl+C stops a method that has run for more than half a second.

A **sketch** is the short form, for drawings that move. A file with `def draw(canvas, time)` at the
start of a line, and no class derived from `App`, becomes the body of an app whose `draw` runs about
30 times a second, `time` in seconds since the window opened:

```ruby
def draw(canvas, time)
  canvas.clear(Theme::WINDOW)
  canvas.circle(width / 2, (height / 2) + (Math.sin(time * 3) * 80), 20, Theme.accent)
end
```

After F5, the window follows the text: 0.4 s after the last key the file is evaluated again, and
`time` runs on. `mouse_x`, `mouse_y` (nil before the pointer was in the window, -1 after it left) and
`mouse_down` say where the pointer is; other methods and constants of the file belong to the sketch.
`orbits.rb` on a new disk is one. `examples` in the Terminal writes both example files again.

What differs from a compiled app:

- A script cannot derive from a compiled class, so the file is evaluated inside `module Live`, where
  `App` is an interpreted copy of `lib/app.rb`. The class is `Live::Scribble`; a `class` line must
  read `class Name < App` to be found. Methods defined outside the classes are there for all of them.
- The interpreter sees the kernel's classes and their public methods, but not its constants. `Theme`'s
  colors and `Gfx`'s fonts are told to it by name (`LivePrelude`); `test/live_prelude_check.rb` checks
  that the list and the copy of `App` are complete. Other constants (`Window::TITLE_H`, `UI::FOCUS`)
  are not there.
- Speed: every call across the bridge costs well under a microsecond on the PC, but the app's own Ruby is
  interpreted. A few hundred drawing calls per frame are fine; a loop over every pixel is not.
  Leave the pixels to `Canvas`.
- Multitasking stays cooperative: while a method of a live app runs, nothing else does.
- A file whose class has the name of a compiled class (`Notes`) is fine, but `Live::` hides nothing
  else: `RubyOS`, `Canvas`, `Port` are the kernel's own, and a live app can break them as irb can.

## Drawing (`lib/gfx.rb`)

Colors are `0xAARRGGBB` Integers; alpha below 255 blends. `Gfx.rgb(r, g, b, a = 255)`,
`Gfx.mix(from, to, amount_0_to_255)`, `Gfx.alpha(color, a)`.

| Canvas method | |
|---|---|
| `clear(color)`, `fill(x, y, w, h, color)` | |
| `grad(x, y, w, h, from, to, horizontal: false)` | gradient |
| `rrect(x, y, w, h, radius, color)`, `rrect_line(...)` | rounded rectangle, anti-aliased |
| `circle(cx, cy, radius, color)`, `line(x0, y0, x1, y1, color)`, `tri(x0, y0, x1, y1, x2, y2, color)` | |
| `shadow(x, y, w, h, radius, size, alpha)` | soft drop shadow |
| `text(x, y, str, color, font = Gfx::UI)` → x after the text | `y` is the top of the line |
| `text_w(str, font)`, `font_h(font)`, `text_center(x, y, w, h, str, color, font)` | |
| `button(x, y, w, h, label, hot: false, primary: false)` | standard button |
| `clip(x, y, w, h)`, `noclip` | |
| `draw(src, x, y)`, `draw_alpha(src, x, y)`, `blit(src, dx, dy, sx:, sy:, w:, h:, alpha:, per_pixel:)`, `blit_round(src, dx, dy, radius, which)`, `scale(src, x, y, w, h)` | other canvases; `per_pixel: true` blends by each source pixel's alpha |

Fonts: `Gfx::UI` (14 px), `BOLD`, `MONO` (14 px, fixed width), `SMALL` (12),
`TITLE` (22), `HUGE` (56). Glyphs: ASCII, Latin-1 letters and
`—–‘’“”•…▶◀■●○♪♫✓✕↑↓←→↖↗↘↙☰★☀°±×÷€£¥©⏸⏮⏭⏹⚙⌫▲▼◆█▌│─`; others draw as `?`.
To add glyphs, extend `EXTRA` in `tools/mkfont.py` and regenerate
`lib/font_data.rb`.

Colors from `Theme`: `WINDOW` (app background), `PANEL`, `FIELD`, `BORDER`,
`TEXT`, `DIM`, `FAINT`, `ACCENT` (ruby red), `ACCENT2`, `BLUE`, `GREEN`,
`YELLOW`, `ORANGE`, `SELECTION`. `Theme.accent` is the accent color chosen in Settings
(`Theme::ACCENT` is its default) and `Theme.accent_light` a lighter shade of it. Use them so the apps look like one system:
dark surfaces, 8–10 px rounded corners, 16 px margins, one accent color.

## Shared pieces (`lib/ui.rb`, `lib/clipboard.rb`)

- `Clipboard.text`, `Clipboard.text=`, `Clipboard.empty?`: one text for the whole system.
- `ShareLink` (`apps/share_link.rb`): `ShareLink.in_browser?`, `ShareLink.link(name, text)` → the page
  address that opens the text in Code, `ShareLink.copy(name, text)` → copies it and answers what to tell
  the user. `Base64Url.encode`, `decode`, `valid?` (`lib/base64url.rb`). The link opens an app with
  `?app=Name`; a program from a link is shown, never run or saved (README, "Share links").
- `UI.text_fit(canvas, x, y, text, room, color, font)` draws text cut with an
  ellipsis to `room` pixels; `UI.ellipsis` only cuts.
- `UI.wrap(text, columns)` → lines broken at spaces.
- `UI.scrollbar(canvas, x, y, w, h, first, shown, total)`, `UI.inside?(rect, x, y)`,
  `UI.disabled_button(canvas, x, y, w, h, label)`, `UI.mono_w`.
- `TextField.new(text, limit)`: a one-line field with a cursor, Home/End,
  Delete, select-all and the clipboard. Pass keys to `key(event)` (true when it
  used the key) and draw it with `draw(canvas, x, y, w, h, focused:, placeholder:)`.
- `DropList.new(empty_text)`: a list that drops down from a button:
  `open(items, x, y, w, room_h)`, `hover?(x, y)`, `item_at(x, y)`, `draw(canvas, current)`.
- `Serial.lines`: the last 200 lines of the kernel log. `Task#busy_ticks`: the
  10 ms ticks the scheduler counted inside a task's steps.

## Race scenes (`apps/race/`)

Race runs one file twice: compiled into the kernel, and as text in the interpreter. A scene is a
class in a file of its own that both Spinel and Fluxpinel accept and that uses nothing but itself
(no `Canvas`, no other class of the kernel: the interpreted copy must not call compiled code):

- `initialize(width, height)`, `units` (the units of work in a round: rows of a picture),
  `start(round)`, `advance(count)` (does at most `count` more units and answers how many of the
  round are done), `pixels` (an Array of `0xAARRGGBB` Integers, `width * height` of them).
- No `#{...}` and no backslash in the file: `tools/race_sources.rb` copies it into a heredoc.

After changing a scene run `ruby tools/race_sources.rb`: it writes `apps/race/sources.rb`, the
files' text as Strings (`--check` fails when that file is out of date). To add a scene, add it to
the tool's `SCENES`, to `RaceScenes` and to the `case`s of `CompiledEngine` in `apps/race/engines.rb`.
`RaceLane` times only `advance`, with `PreciseTime.micros` (the timer chip's counter, about a
microsecond fine; in `apps/system_monitor.rb`).

## Build and test

```sh
SPINEL=/root/workspace/rubyos/vendor/spinel RUBYOS_RT=/root/workspace/rubyos/build/rt.a ./build.sh
docker run --rm -e BOOT_WAIT=30 -v $PWD:/os rubyos-qemu sh /os/drive.sh NAME "!dclick 66 46" "!sleep 3" "~print 1" "!sendkey f5" "!shot NAME-a"
python3 -c "from PIL import Image; Image.open('NAME-a.ppm').save('NAME-a.png')"   # then look at it
```

The build takes about a minute; the desktop is up about 30 s after boot
(QEMU emulates the CPU). `drive.sh` arguments: plain text is typed and Enter
pressed; `~text` is typed without Enter; `!click X Y` / `!dclick X Y` click
at screen coordinates; `!sendkey f5` (or `ctrl-s`, `ret`, `up`...) sends a key;
`!sleep N`; `!shot NAME` saves `NAME.ppm`. The serial log (`Serial.log` and
crashes) goes to `NAME.log`, the sound card's output to `NAME.wav`.
To drag, hold the button with monitor commands: `"!home" "!mouse_move 200 79" "!mouse_button 1"
"!mouse_move 60 40" "!mouse_button 0"`. `!mouse_move 0 0 -1` turns the wheel one step down
(`event.wheel` is 1) and `!mouse_move 0 0 1` one step up. `!sendkey alt-tab 3000` presses Alt,
Tab three seconds later, and lets go after three more: the way to see the window switcher.
On a disk without `welcome=no` in `settings` (a blank one, or `RUBYOS_DISK=none`) the Welcome window is
open after boot, in the middle of the screen. It closes by itself when any other window opens, and that
window goes where it would have gone without it, so recipes need not care; `"!sendkey ret"` as the first
argument starts the tour instead (about a minute; the log has a `tour:` line per step).
Files written in one run are there in the next: the disk is `build/disk.img`. Delete it for a fresh
one, or pass `-e RUBYOS_DISK=/os/build/other.img` or `-e RUBYOS_DISK=none`.
Desktop icons sit in a column at x = 66, y = 46 + 92 × index (7 per column, next column
104 px to the right), in `Apps::ON_DESKTOP` order (`Apps::NAMES` without Welcome, which is in the start menu only);
the start menu lists 9 apps per column;
the start menu button is at (28, 696). The screen is 1280 × 720.
