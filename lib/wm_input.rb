# WM, continued: what the keyboard and the mouse do.
class WM
  # where a dragged window would snap to when let go
  SNAP_NONE = 0
  SNAP_LEFT = 1
  SNAP_RIGHT = 2
  SNAP_TOP = 3
  DOUBLE_CLICK_TICKS = 40
  PULL_OUT_DISTANCE = 6 # a docked window follows the pointer only after this many pixels

  def setup_input
    @keyboard = Keyboard.new
    @mouse = Mouse.new(@w, @h)
    @mouse.setup
    @pointer_x = @mouse.x
    @pointer_y = @mouse.y
    @last_buttons = 0
    @drag = nil       # the window being moved or resized
    @resizing = false
    @drag_dx = 0      # from the window's corner to the pointer
    @drag_dy = 0
    @press_x = 0      # where the drag began
    @press_y = 0
    @drag_pending = false
    @snap = SNAP_NONE
    @capture = nil    # the window whose app gets the drag and the release
    @hover = nil      # the window whose app last got a move
    @last_click = 0
    @last_click_x = 0
    @last_click_y = 0
  end

  # ---- keyboard ----
  # Ctrl+C, pressed while a program runs and no frame reads the keyboard
  # (Scheduler#stop_requested?)
  def interrupt_key?
    poll_other_input
    @keyboard.interrupt_pressed?
  end

  def handle_keys
    poll_other_input
    @keyboard.poll.each { |event| key(event) }
    finish_switching if switching? && !@keyboard.alt_held?
  end

  def key(event)
    return if Tour.visitor_key?(event) # the tour ends at the visitor's first key

    if switching?
      switcher_key(event)
    elsif @menu_open
      menu_key(event)
    elsif event.alt && event.name == 'tab'
      start_switching(event.shift)
    elsif menu_shortcut?(event)
      toggle_menu
    elsif event.ctrl && event.alt && event.name == 'd'
      toggle_desktop
    elsif event.ctrl && event.name == 'w' && @focus
      close(@focus)
    elsif @focus
      @focus.app.key(event)
    elsif icon_pager_visible?
      icon_pager_key(event)
    end
  end

  def icon_pager_key(event)
    case event.name
    when 'left', 'pgup', 'pageup' then icon_page_step(-1)
    when 'right', 'pgdn', 'pagedown' then icon_page_step(1)
    end
  end

  # input from elsewhere than the PS/2 ports: the browser page, USB
  def poll_other_input
    @host_link&.poll(@keyboard, @mouse)
    Usb.poll(@keyboard, @mouse)
  end

  # the logo key, or Ctrl+Esc for keyboards (and browsers) that keep it
  def menu_shortcut?(event) = event.name == 'super' || (event.ctrl && event.name == 'esc')

  # ---- mouse ----
  def handle_mouse
    @mouse.poll
    Usb.poll(@keyboard, @mouse)
    wheel = @mouse.take_wheel
    turn_wheel(wheel) if wheel != 0
    @mouse.take_states.each { |x, y, buttons, clicks| mouse_state(x, y, buttons, clicks) }
  end

  def turn_wheel(wheel)
    if @menu_open && menu_contains?(@pointer_x, @pointer_y) && menu_pager_visible?
      menu_page_step(wheel > 0 ? 1 : -1)
      return
    end
    win = pointer_window(@pointer_x, @pointer_y)
    if win
      win.app.mouse(client_event('wheel', win, @pointer_x, @pointer_y, 0, wheel, 1))
    elsif !@menu_open && icon_pager_visible?
      icon_page_step(wheel > 0 ? 1 : -1)
    end
  end

  # a mouse event for the window's app, in the coordinates of its client area
  def client_event(kind, win, x, y, button, wheel, clicks)
    MouseEvent.new(kind, x - win.x, y - win.y - Window::TITLE_H, button, wheel, clicks)
  end

  # one report from the mouse: where it is and which buttons are down
  def mouse_state(x, y, buttons, clicks)
    @pointer_x = x
    @pointer_y = y
    pressed = buttons & ~@last_buttons
    released = @last_buttons & ~buttons
    @last_buttons = buttons
    button = WM.button_number(buttons | released)
    if pressed != 0
      press(x, y, button, clicks)
    elsif released != 0
      release(x, y, button)
    elsif @drag
      drag_window_to(x, y)
    elsif @capture
      @capture.app.mouse(client_event('drag', @capture, x, y, button, 0, 1))
    else
      hover(x, y)
    end
  end

  # 1 left, 2 right, 3 middle, from the mouse's button bits
  def self.button_number(bits)
    return 1 if bits & 1 != 0

    bits & 2 == 0 ? 3 : 2
  end

  # the window under the pointer; none under the taskbar or the open start menu
  def pointer_window(x, y)
    return nil if y >= bar_top || (@menu_open && menu_contains?(x, y))

    window_at(x, y)
  end

  def window_at(x, y) = @windows.reverse.find { |win| !win.minimized && win.contains?(x, y) }

  # clicks: 2 when the host saw a double click, 0 when it is ours to time
  def press(x, y, button, clicks)
    Tour.visitor_took_over? # and at their first click, which then does what it always does
    double = double_click?(x, y) || clicks >= 2
    return if @menu_open && menu_consumed?(x, y)
    return taskbar_click(x, y) if y >= bar_top

    win = window_at(x, y)
    if win
      press_window(win, x, y, button, double)
    elsif icon_pager_visible? && point_in?(icon_pager_prev_rect, x, y)
      icon_page_step(-1)
    elsif icon_pager_visible? && point_in?(icon_pager_next_rect, x, y)
      icon_page_step(1)
    else
      icon = icon_at(x, y)
      RubyOS.launch(RubyOS.desktop_names[icon]) if icon >= 0 && double
    end
  end

  # remembers this click; true when it completes a double click
  def double_click?(x, y)
    now = HW.hw_ticks
    double = now - @last_click < DOUBLE_CLICK_TICKS && (x - @last_click_x).abs < 6 && (y - @last_click_y).abs < 6
    @last_click = double ? 0 : now
    @last_click_x = x
    @last_click_y = y
    double
  end

  def press_window(win, x, y, button, double)
    focus(win) unless win == @focus
    if win.in_title?(x, y)
      press_title(win, x, y, double)
    elsif win.in_grip?(x, y)
      win.detach
      start_drag(win, win.x + win.w - x, win.y + win.h - y, resizing: true)
    else
      @capture = win
      win.app.mouse(client_event('down', win, x, y, button, 0, double ? 2 : 1))
    end
  end

  def press_title(win, x, y, double)
    case win.light_at(x, y)
    when 0 then close(win)
    when 1 then minimize(win)
    when 2 then maximize(win)
    else
      double ? maximize(win) : start_drag(win, x - win.x, y - win.y)
    end
  end

  def start_drag(win, offset_x, offset_y, resizing: false)
    @drag = win
    @resizing = resizing
    @drag_dx = offset_x
    @drag_dy = offset_y
    @press_x = @pointer_x
    @press_y = @pointer_y
    @drag_pending = false
  end

  def release(x, y, button)
    win = @capture
    if win
      @capture = nil
      win.app.mouse(client_event('up', win, x, y, button, 0, 1))
    end
    win = @drag
    return unless win

    follow_pointer
    @drag = nil
    snap(win) if @snap != SNAP_NONE
  end

  # The window itself moves once a frame (follow_pointer), however many
  # reports the mouse sent; here only the snap preview is kept up to date.
  def drag_window_to(x, y)
    @drag_pending = true
    return if @resizing

    zone = snap_zone(x, y)
    return if zone == @snap

    damage_rect(snap_rect(@snap)) if @snap != SNAP_NONE
    @snap = zone
    damage_rect(snap_rect(zone)) if zone != SNAP_NONE
  end

  # the top edge of the screen maximizes, the left and right edges take half of it
  def snap_zone(x, y)
    return SNAP_TOP if y <= 0
    return SNAP_LEFT if x <= 0
    return SNAP_RIGHT if x >= @w - 1

    SNAP_NONE
  end

  # where a window snapped to the zone goes
  def snap_rect(zone)
    half = @w / 2
    case zone
    when SNAP_LEFT then Rect.new(0, 0, half, bar_top)
    when SNAP_RIGHT then Rect.new(half, 0, @w, bar_top)
    else Rect.new(0, 0, @w, bar_top)
    end
  end

  def snap(win)
    place = snap_rect(@snap)
    damage_rect(place)
    damage_window(win)
    if @snap == SNAP_TOP
      win.toggle_maximize(@w, @h) unless win.maximized?
    else
      # the place to come back to is on the screen, not where the pointer dragged it
      win.x = win.x.clamp(0, [@w - win.w, 0].max)
      win.y = win.y.clamp(0, [bar_top - win.h, 0].max)
      win.dock(place.left, place.top, place.width, place.height)
    end
    @snap = SNAP_NONE
    damage_window(win)
  end

  # moves or resizes the dragged window to where the pointer is now
  def follow_pointer
    return unless @drag && @drag_pending

    @drag_pending = false
    win = @drag
    damage_window(win)
    if @resizing
      win.resize(@pointer_x - win.x + @drag_dx, @pointer_y - win.y - Window::TITLE_H + @drag_dy)
    else
      move_dragged(win)
    end
    damage_window(win)
  end

  def move_dragged(win)
    if win.docked?
      return if (@pointer_x - @press_x).abs + (@pointer_y - @press_y).abs < PULL_OUT_DISTANCE

      pull_out_of_dock(win)
    end
    win.x = @pointer_x - @drag_dx
    win.y = (@pointer_y - @drag_dy).clamp(0, bar_top - Window::TITLE_H)
  end

  # A maximized or snapped window that is dragged gets its old size back; the
  # pointer keeps hold of the same part of the title bar.
  def pull_out_of_dock(win)
    grabbed = @drag_dx * 256 / win.w
    win.undock
    @drag_dx = win.w * grabbed / 256
  end

  def hover(x, y)
    win = pointer_window(x, y)
    hover_client(win && win.in_client?(x, y) ? win : nil, x, y)
    on_desktop = win.nil? && y < bar_top && !(@menu_open && menu_contains?(x, y))
    hover_icon(on_desktop ? icon_at(x, y) : -1)
    hover_settings(y >= bar_top && point_in?(settings_button_rect, x, y))
    hover_menu(menu_item_at(x, y)) if @menu_open
  end

  # Tells the app under the pointer where it is. The app the pointer just
  # left gets a last move to (-1, -1), so that it can clear its highlight.
  def hover_client(win, x, y)
    before = @hover
    before.app.mouse(MouseEvent.new('move', -1, -1, 0, 0)) if before && before != win
    @hover = win
    return unless win

    win.app.mouse(client_event('move', win, x, y, 0, 0, 1))
  end
end
