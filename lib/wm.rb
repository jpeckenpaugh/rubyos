# The window manager and compositor: windows with shadows and rounded
# corners, a frosted taskbar, a start menu, desktop icons and toasts.
#
# It draws on a back buffer and copies to the screen only what changed (see
# Damage). The mouse pointer is not part of the back buffer: it is drawn
# straight onto the screen, so moving it composes nothing.
#
# The class continues in wm_input.rb (keyboard and mouse), wm_shell.rb
# (taskbar, start menu, icons, window switcher) and wm_draw.rb (drawing).
require_relative 'damage'
require_relative 'window'
require_relative 'frost'
require_relative 'wm_input'
require_relative 'wm_shell'
require_relative 'wm_draw'
require_relative 'wm_caption'

class WM
  TASKBAR_H = 48
  CLOCK_CHECK_TICKS = 50 # the taskbar clock looks at the hardware clock twice a second

  attr_reader :w, :h, :windows

  # host_link: input from a host that writes to video memory (HostLink), or nil
  def initialize(w, h, lfb, host_link)
    @host_link = host_link
    @w = w
    @h = h
    @lfb = lfb
    @back = Canvas.new(w, h)
    @wallpaper = Wallpaper.paint(w, h)
    @frost = Frost.new(@wallpaper)
    @bar_glass = make_bar_glass
    @damage = Damage.new(w, h)
    @clip = Rect.new(0, 0, w, h)
    @windows = []
    @focus = nil
    @toasts = []
    @toast_until = []
    @clock = ''
    @clock_checked = 0
    setup_input
    setup_shell
    setup_pointer
    setup_caption
    damage_all
  end

  # ---- damage: what to draw again in the next frame ----
  def damage(x, y, w, h) = @damage.add(x, y, w, h)
  def damage_all = damage(0, 0, @w, @h)

  def damage_rect(rect) = damage(rect.left, rect.top, rect.width, rect.height)

  # the window with its shadow
  def damage_window(win) = damage_rect(win.bounds)

  # the title bar, the outline and the shadow, but not the client area:
  # what changes when a window gains or loses the focus
  def damage_chrome(win)
    client = Rect.new(win.x + 1, win.y + Window::TITLE_H, win.x + win.w - 1, win.y + win.h - Window::RADIUS)
    win.bounds.around(client).each { |strip| damage_rect(strip) }
  end

  def damage_taskbar = damage(0, bar_top, @w, TASKBAR_H)
  def bar_top = @h - TASKBAR_H

  # ---- windows ----
  # A new window goes to the middle of the desktop beside the icons, a step
  # right of and below the window before it. One too wide for that room takes
  # the whole width, and covers icons.
  def new_window_left(width)
    room_left = icons_right
    room_left = 0 if width > @w - room_left
    middle = room_left + ((@w - room_left - width) / 2)
    (middle + (@windows.size * 28) - 60).clamp(room_left, [@w - width, room_left].max)
  end

  def new_window_top(height)
    middle = (@h - TASKBAR_H - height - Window::TITLE_H) / 2
    (middle + (@windows.size * 24) - 40).clamp(0, @h - TASKBAR_H - 60)
  end

  def compact_viewport? = @w <= 768

  # The screen changed size (the Linux host resized its framebuffer): rebuild
  # the buffers and fit the open windows to the new desktop. The same
  # compact/tablet/mobile width thresholds as open() apply.
  def resize(w, h)
    return if w == @w && h == @h

    was_compact = compact_viewport?
    @w = w
    @h = h
    @lfb = Screen.origin
    @back = Canvas.new(w, h)
    @wallpaper = Wallpaper.paint(w, h)
    @frost = Frost.new(@wallpaper)
    @bar_glass = make_bar_glass
    @damage = Damage.new(w, h)
    @clip = Rect.new(0, 0, w, h)
    @mouse.resize(w, h)
    @pointer_x = @pointer_x.clamp(0, [w - 1, 0].max)
    @pointer_y = @pointer_y.clamp(0, [h - 1, 0].max)
    setup_pointer
    @menu_open = false
    @drag = nil
    @resizing = false
    @snap = SNAP_NONE
    @capture = nil
    @hover = nil
    compact = compact_viewport?
    max_w = w
    max_h = h - TASKBAR_H - Window::TITLE_H
    @windows.each do |win|
      if compact
        unless win.maximized?
          win.toggle_maximize(w, h)
          win.compact_maximized = true
        else
          win.dock(0, 0, w, h - TASKBAR_H)
        end
      elsif was_compact && win.compact_maximized
        win.toggle_maximize(w, h)
        win.compact_maximized = false
      elsif win.maximized? || win.docked?
        win.dock(0, 0, w, h - TASKBAR_H)
      end
      win.resize([win.cw, max_w].min, [win.ch, max_h].min) if win.cw > max_w || win.ch > max_h
      win.x = win.x.clamp(0, [w - win.w, 0].max)
      win.y = win.y.clamp(0, [h - TASKBAR_H - win.h, 0].max)
    end
    damage_all
  end

  def open(app)
    Welcome.step_aside # the greeting makes room: the new window goes where it would without it
    cw, ch = app.initial_size
    win = Window.new(app, new_window_left(cw), new_window_top(ch), cw, ch)
    app.window = win
    if compact_viewport?
      win.toggle_maximize(@w, @h)
      win.compact_maximized = true
    end
    @windows << win
    @buttons << win
    focus(win)
    damage_window(win)
    win
  end

  def close(win)
    win.app.closed
    forget(win)
    @windows.delete(win)
    @buttons.delete(win)
    RubyOS.stdout_sink = nil if RubyOS.stdout_sink == win.app
    damage_window(win)
    focus_topmost if @focus == win
    win.app.tick # its last one for now: a game sees that it lost the focus and pauses
    damage_taskbar
  end

  # raises the window and gives it the keyboard; nil takes the focus away
  def focus(win)
    before = @focus
    @focus = win
    damage_chrome(before) if before && before != win && !before.minimized
    raise_window(win) if win
    damage_taskbar
  end

  def focused = @focus

  def minimize(win)
    win.minimized = true
    forget(win)
    damage_window(win)
    focus_topmost if @focus == win
    damage_taskbar
  end

  def maximize(win)
    damage_window(win)
    win.toggle_maximize(@w, @h)
    damage_window(win)
  end

  # a message in the corner for three seconds
  # a message drawn at once, for when no frame will come for a while
  def announce(text) = Banner.show(self, @back, @lfb, text)

  def notify(text)
    @toasts << text
    @toast_until << (HW.hw_ticks + 300)
    damage_toasts
  end

  # ---- a frame: input, apps, then the screen ----
  def frame
    handle_keys
    handle_mouse
    follow_pointer
    drain_stdout
    @windows.each { |win| win.app.tick unless win.minimized }
    tick_chrome
    refresh_titles
    redraw_apps
    composite
  end

  def drain_stdout
    out = +''
    while (b = HW.hw_stdout) >= 0
      out << b.chr
    end
    return if out.empty?

    sink = RubyOS.stdout_sink
    sink ? sink.write(out) : Serial.log(out)
  end

  private

  def raise_window(win)
    on_top = @windows.last == win && !win.minimized
    @windows.delete(win)
    @windows << win
    win.minimized = false
    # a window that was on top already shows all of its client area
    on_top ? damage_chrome(win) : damage_window(win)
  end

  def focus_topmost
    @focus = nil
    top = @windows.reverse.find { |win| !win.minimized }
    focus(top) if top
  end

  # the window is going away or out of sight: nothing may point at it
  def forget(win)
    if @drag == win
      @drag = nil
      damage_rect(snap_rect(@snap)) if @snap != SNAP_NONE
      @snap = SNAP_NONE
    end
    @capture = nil if @capture == win
    @hover = nil if @hover == win
  end

  def tick_chrome
    now = HW.hw_ticks
    if now - @clock_checked >= CLOCK_CHECK_TICKS
      @clock_checked = now
      time = Clock.label
      if time != @clock
        old_left = settings_button_rect.left
        @clock = time
        left = [old_left, settings_button_rect.left].min
        damage(left, bar_top, @w - left, TASKBAR_H)
      end
    end
    expire_toasts(now)
  end

  def expire_toasts(now)
    return if @toast_until.empty? || @toast_until[0] >= now

    damage_toasts
    while !@toast_until.empty? && @toast_until[0] < now
      @toasts.shift
      @toast_until.shift
    end
    damage_toasts # the ones left moved up
  end

  # an app whose title changed gets its title bar and taskbar button drawn again
  def refresh_titles
    @windows.each do |win|
      title = win.app.title
      next if title == win.shown_title

      win.shown_title = title
      damage(win.x, win.y, win.w, Window::TITLE_H) unless win.minimized
      damage_taskbar
    end
  end

  def redraw_apps
    @windows.each do |win|
      # a minimized window keeps its dirty flag, so it is drawn when restored
      next unless win.dirty && !win.minimized

      win.dirty = false
      win.canvas.noclip
      win.app.draw(win.canvas)
      damage(win.x, win.y + Window::TITLE_H, win.cw, win.ch)
    end
  end
end
