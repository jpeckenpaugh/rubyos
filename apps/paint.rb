# Paint: brush, shapes, text, flood fill and eraser on a picture that is
# saved to RubyOS.files as text (PaintFile). In a window smaller than the
# picture the view scrolls: the wheel, the arrow keys, or a drag with the
# right button.
class Paint < App
  TOOLS = %w[Brush Line Rectangle Ellipse Fill Eraser Text].freeze
  TOOL_KEYS = 'blrefxt'.freeze # the key that picks each tool
  BRUSH_RADII = [1, 3, 6, 12].freeze
  TEXT_FONTS = [Gfx::SMALL, Gfx::UI, Gfx::TITLE, Gfx::HUGE].freeze # by brush size
  PALETTE = [
    0xFF101118, 0xFF5A5F73, 0xFFB4B8C8, 0xFFFFFFFF, 0xFFE5245E, 0xFFFF8A3D, 0xFFFFC145, 0xFF3DD68C,
    0xFF0EA5A4, 0xFF4C9AFF, 0xFF7C5CFF, 0xFFD946EF, 0xFFFF6B95, 0xFF8B5A2B, 0xFF1E3A8A, 0xFF14532D
  ].freeze
  PAPER = 0xFFFFFFFF
  IMAGE_W = 640
  IMAGE_H = 380
  MARGIN = 16
  TOOL_W = 60
  TOOL_H = 48
  SMALL_TOOL_H = 32 # without the label, in a low window
  AREA_X = MARGIN + TOOL_W + MARGIN
  AREA_Y = 64
  SWATCH = 26
  SWATCH_STEP = SWATCH + 6
  UNDO_STEPS = 8
  FILE_FIELD_W = 176
  BAR_LABELS = %w[Open Save Undo Clear].freeze
  BAR_BUTTON_W = 64
  SCROLL_STEP = 40

  def title = file_name.empty? ? 'Paint' : "Paint — #{file_name}"
  def icon_glyph = '★'
  def icon_color = 0xFFD946EF
  def initial_size = [AREA_X + IMAGE_W + MARGIN, AREA_Y + IMAGE_H + 64]

  def initialize
    super
    @image = Canvas.new(IMAGE_W, IMAGE_H, PAPER)
    @chrome = Canvas.new(1, 1)
    @chrome_stale = true
    @tool = 'Brush'
    @size = 1 # index into BRUSH_RADII and TEXT_FONTS
    @color = PALETTE[0]
    @custom_color = 0xFF2DD4BF # the last swatch: what the color picker mixed
    @undo = []
    @name = TextField.new(unused_name, 28)
    @editing_name = false
    @files = DropList.new('No pictures saved yet')
    @picker = ColorPicker.new
    @hover = ''
    @dragging = false
    @panning = false
    @view_x = 0
    @view_y = 0
    @start_x = 0
    @start_y = 0
    @last_x = 0
    @last_y = 0
    @typing = false
    @typed = +''
  end

  def file_name = @name.text
  def radius = BRUSH_RADII[@size]

  # ---- layout: the palette wraps and the tools shrink in a small window ----

  def tool_h = height >= 490 ? TOOL_H : SMALL_TOOL_H
  def tool_rect(index) = [MARGIN, MARGIN + (index * (tool_h + 6)), TOOL_W, tool_h]
  def swatches_per_row = [(width - AREA_X - MARGIN - 56) / SWATCH_STEP, 1].max
  # the swatches are the palette and the custom color
  def palette_rows = (PALETTE.size + swatches_per_row) / swatches_per_row
  def bottom_h = [64, (palette_rows * SWATCH_STEP) + 30].max
  def area_w = (width - AREA_X - MARGIN).clamp(0, IMAGE_W)
  def area_h = (height - AREA_Y - bottom_h).clamp(0, IMAGE_H)
  def area_rect = [AREA_X, AREA_Y, area_w, area_h]
  def palette_y = AREA_Y + area_h + 16
  def file_field_w = (width - AREA_X - MARGIN - (BAR_LABELS.size * (BAR_BUTTON_W + 8)) - 16).clamp(90, FILE_FIELD_W)
  def file_field_rect = [AREA_X, MARGIN, file_field_w, 32]

  def size_rect(index)
    top = tool_rect(TOOLS.size)[1] + (tool_h == TOOL_H ? 28 : 6)
    [MARGIN + ((index % 2) * 32), top + ((index / 2) * 32), 28, 28]
  end

  def swatch_rect(index)
    [AREA_X + 56 + ((index % swatches_per_row) * SWATCH_STEP),
     palette_y + 7 + ((index / swatches_per_row) * SWATCH_STEP), SWATCH, SWATCH]
  end

  def swatch_color(index) = index < PALETTE.size ? PALETTE[index] : @custom_color
  def color_tile_rect = [AREA_X, palette_y, 40, 40]

  # [label, x, width] of the buttons in the file bar
  def bar_buttons
    x = AREA_X + file_field_w + 8
    BAR_LABELS.map do |label|
      button = [label, x, BAR_BUTTON_W]
      x += BAR_BUTTON_W + (label == 'Save' ? 24 : 8) # a gap between the file and the picture buttons
      button
    end
  end

  # the view stays inside the picture
  def scroll_view(dx, dy)
    @view_x = (@view_x + dx).clamp(0, IMAGE_W - area_w)
    @view_y = (@view_y + dy).clamp(0, IMAGE_H - area_h)
    invalidate
  end

  def resized(_width, _height) = scroll_view(0, 0)

  # ---- drawing the window: the chrome is cached, the picture copied over it ----

  def draw(canvas)
    rebuild_chrome if @chrome_stale || @chrome.w != width || @chrome.h != height
    canvas.draw(@chrome, 0, 0)
    canvas.clip(AREA_X, AREA_Y, area_w, area_h)
    canvas.blit(@image, AREA_X, AREA_Y, sx: @view_x, sy: @view_y, w: area_w, h: area_h)
    draw_shape(canvas, AREA_X - @view_x, AREA_Y - @view_y, @last_x, @last_y) if @dragging && shape_tool?
    draw_typed_text(canvas) if @typing
    draw_view_bars(canvas)
    canvas.noclip
    @files.draw(canvas, file_name) if @files.open?
    @picker.draw(canvas, @color) if @picker.open?
  end

  # where the view is in the picture, when the picture is bigger than the window
  def draw_view_bars(canvas)
    UI.scrollbar(canvas, AREA_X, AREA_Y, area_w, area_h, @view_y, area_h, IMAGE_H)
    return if area_w >= IMAGE_W || area_w < 40

    thumb = [area_w * area_w / IMAGE_W, 20].max
    left = AREA_X + 4 + ((area_w - 8 - thumb) * @view_x / (IMAGE_W - area_w))
    canvas.rrect(left, AREA_Y + area_h - 8, thumb, 4, 2, 0x80000000)
  end

  def changed_chrome
    @chrome_stale = true
    invalidate
  end

  def rebuild_chrome
    @chrome = Canvas.new(width, height, Theme::WINDOW)
    @chrome_stale = false
    c = @chrome
    c.rrect(AREA_X - 1, AREA_Y - 1, area_w + 2, area_h + 2, 4, Theme::BORDER)
    TOOLS.each_with_index { |tool, index| draw_tool_button(c, tool, index) }
    draw_sizes(c)
    draw_file_bar(c)
    draw_palette(c)
    draw_status(c)
  end

  # ---- the tool panel ----

  def draw_tool_button(c, tool, index)
    x, y, w, h = tool_rect(index)
    if tool == @tool
      c.rrect(x, y, w, h, 8, Theme::SELECTION)
      c.rrect_line(x, y, w, h, 8, Theme::BLUE)
    elsif @hover == tool
      c.rrect(x, y, w, h, 8, Theme::PANEL)
    end
    PaintIcons.draw(c, tool, x + (w / 2), y + (h == TOOL_H ? 18 : h / 2), tool == @tool ? Theme::TEXT : Theme::DIM)
    return unless h == TOOL_H

    label = tool == 'Rectangle' ? 'Rect' : tool
    c.text_center(x, y + 30, w, 16, label, tool == @tool ? Theme::TEXT : Theme::DIM, Gfx::SMALL)
  end

  def draw_sizes(c)
    c.text_center(MARGIN, size_rect(0)[1] - 18, TOOL_W, 16, 'Size', Theme::FAINT, Gfx::SMALL) if tool_h == TOOL_H
    BRUSH_RADII.each_with_index do |brush_radius, index|
      x, y, w, h = size_rect(index)
      selected = index == @size
      c.rrect(x, y, w, h, 7, selected ? Theme::SELECTION : Theme::PANEL)
      c.circle(x + (w / 2), y + (h / 2), [brush_radius + 1, 10].min, selected ? Theme::TEXT : Theme::DIM)
    end
  end

  # ---- the file bar: name, Open, Save, Undo, Clear ----

  def draw_file_bar(c)
    x, y, w, h = file_field_rect
    @name.draw(c, x, y, w, h, focused: @editing_name, placeholder: 'File name')
    bar_buttons.each do |label, left, size|
      next UI.disabled_button(c, left, y, size, h, label) if label == 'Undo' && @undo.empty?

      text = label == 'Open' ? 'Open ▼' : label
      hot = @hover == label || (label == 'Open' && @files.open?)
      c.button(left, y, size, h, text, hot: hot, primary: label == 'Save')
    end
  end

  # ---- the palette: the color in use (a click mixes one), then the swatches ----

  def draw_palette(c)
    x, y, w, h = color_tile_rect
    c.rrect(x, y, w, h, 9, @hover == 'mix' || @picker.open? ? Theme::TEXT : Theme::BORDER)
    c.rrect(x + 3, y + 3, w - 6, h - 6, 7, @color)
    (PALETTE.size + 1).times do |index|
      left, top, = swatch_rect(index)
      color = swatch_color(index)
      c.rrect(left - 2, top - 2, SWATCH + 4, SWATCH + 4, 8, Theme::TEXT) if color == @color
      c.rrect(left, top, SWATCH, SWATCH, 6, color)
      c.rrect_line(left, top, SWATCH, SWATCH, 6, 0x30FFFFFF)
    end
  end

  # the size of the picture and of the brush, right of the file bar when there is room
  def draw_status(c)
    pixels = @tool == 'Text' ? c.font_h(TEXT_FONTS[@size]) : (2 * radius) + 1
    status = "#{IMAGE_W} × #{IMAGE_H} • #{pixels} px"
    x = width - MARGIN - c.text_w(status, Gfx::SMALL)
    _, left, button_w = bar_buttons.last
    c.text(x, MARGIN + 9, status, Theme::FAINT, Gfx::SMALL) if x > left + button_w + 10
  end

  # ---- the mouse ----

  def mouse(event)
    case event.kind
    when 'down' then press(event)
    when 'drag' then drag(event.x, event.y)
    when 'up' then release
    when 'move' then hover(event.x, event.y)
    when 'leave' then hover(-1, -1)
    when 'wheel' then scroll_view(0, event.wheel * SCROLL_STEP)
    end
  end

  # the tool, size ("size 3"), color ("color 5") or button under (x, y), or ''
  def control_at(x, y)
    TOOLS.each_with_index { |tool, index| return tool if UI.inside?(tool_rect(index), x, y) }
    BRUSH_RADII.each_index { |index| return "size #{index}" if UI.inside?(size_rect(index), x, y) }
    bar_buttons.each { |label, left, size| return label if UI.inside?([left, MARGIN, size, 32], x, y) }
    return 'name' if UI.inside?(file_field_rect, x, y)
    return 'mix' if UI.inside?(color_tile_rect, x, y)

    (PALETTE.size + 1).times { |index| return "color #{index}" if UI.inside?(swatch_rect(index), x, y) }
    ''
  end

  def hover(x, y)
    return changed_chrome if @files.open? && @files.hover?(x, y)

    control = @files.open? || @picker.open? ? '' : control_at(x, y)
    return if control == @hover

    @hover = control
    changed_chrome
  end

  def press(event)
    x = event.x
    y = event.y
    return press_file_list(x, y) if @files.open?
    return if @picker.open? && press_picker?(x, y)

    commit_text
    if UI.inside?(area_rect, x, y)
      event.button == 1 ? start_painting(x - AREA_X + @view_x, y - AREA_Y + @view_y) : start_panning(x, y)
    else
      press_control(control_at(x, y))
    end
  end

  def press_file_list(x, y)
    name = @files.item_at(x, y)
    @files.close
    load_file(name) unless name.empty?
    changed_chrome
  end

  # true when the press was in the open color picker; outside closes it
  def press_picker?(x, y)
    inside = @picker.press?(x, y)
    @picker.close unless inside
    use_mixed_color if inside
    changed_chrome
    inside
  end

  def use_mixed_color
    @custom_color = @picker.color
    @color = @custom_color
  end

  def press_control(control)
    @editing_name = control == 'name'
    if TOOLS.include?(control)
      @tool = control
    elsif control.start_with?('size ')
      @size = control[5, 2].to_i
    elsif control.start_with?('color ')
      @color = swatch_color(control[6, 2].to_i)
    else
      run_command(control)
    end
    changed_chrome
  end

  def run_command(command)
    case command
    when 'Open' then open_file_list
    when 'Save' then save_file
    when 'Undo' then undo
    when 'Clear' then clear_picture
    when 'mix' then open_picker
    end
  end

  def open_file_list
    pictures = RubyOS.files.names.select { |name| name.end_with?('.paint') }
    left = bar_buttons[0][1]
    @files.open(pictures, left, MARGIN + 38, 220, height - MARGIN - 38)
  end

  def open_picker
    @picker.open(AREA_X, [palette_y - ColorPicker::H - 8, 4].max, @color)
  end

  def start_panning(x, y)
    @panning = true
    @last_x = x
    @last_y = y
  end

  # ---- the keyboard ----

  def key(event)
    if event.name == 'esc'
      cancel
    elsif event.ctrl
      run_command({ 's' => 'Save', 'o' => 'Open', 'z' => 'Undo' }.fetch(event.name, ''))
    elsif @editing_name
      edit_name(event)
    elsif @typing
      type_text(event)
    elsif !scroll_key?(event.name)
      pick_tool(event.char)
    end
    changed_chrome
  end

  # Esc closes what is open, and drops the text being typed
  def cancel
    @files.close
    @picker.close
    @editing_name = false
    @typing = false
  end

  def edit_name(event)
    if event.name == 'enter'
      @editing_name = false
    else
      @name.key(event)
    end
    retitle
  end

  def scroll_key?(name)
    case name
    when 'left' then scroll_view(-SCROLL_STEP, 0)
    when 'right' then scroll_view(SCROLL_STEP, 0)
    when 'up' then scroll_view(0, -SCROLL_STEP)
    when 'down' then scroll_view(0, SCROLL_STEP)
    else return false
    end
    true
  end

  # B brush, L line, R rectangle, E ellipse, F fill, X eraser, T text
  def pick_tool(char)
    index = char.empty? ? nil : TOOL_KEYS.index(char.downcase)
    @tool = TOOLS[index] if index
  end

  # ---- painting ----

  def paint_color = @tool == 'Eraser' ? PAPER : @color
  def shape_tool? = %w[Line Rectangle Ellipse].include?(@tool)

  # x and y are in the picture
  def start_painting(x, y)
    @editing_name = false
    @start_x = x
    @start_y = y
    @last_x = x
    @last_y = y
    return start_typing if @tool == 'Text'

    remember_for_undo
    if @tool == 'Fill'
      PaintBrush.flood_fill(@image, x, y, @color)
    else
      @dragging = true
      PaintBrush.stamp(@image, x, y, radius, paint_color) unless shape_tool?
    end
    changed_chrome # the Undo button turns on
  end

  def drag(x, y)
    return pan(x, y) if @panning
    return drag_picker(x) if @picker.open?
    return unless @dragging

    x += @view_x - AREA_X
    y += @view_y - AREA_Y
    PaintBrush.stroke(@image, @last_x, @last_y, x, y, radius, paint_color) unless shape_tool?
    @last_x = x
    @last_y = y
    invalidate
  end

  def drag_picker(x)
    return unless @picker.drag?(x)

    use_mixed_color
    changed_chrome
  end

  # the picture follows the pointer
  def pan(x, y)
    scroll_view(@last_x - x, @last_y - y)
    @last_x = x
    @last_y = y
  end

  def release
    @panning = false
    @picker.release
    return unless @dragging

    @dragging = false
    draw_shape(@image, 0, 0, @last_x, @last_y) if shape_tool?
    invalidate
  end

  # the shape from the press to (x, y), onto canvas with the picture's top left at (left, top)
  def draw_shape(canvas, left, top, x, y)
    x0 = left + @start_x
    y0 = top + @start_y
    x1 = left + x
    y1 = top + y
    case @tool
    when 'Line' then PaintBrush.stroke(canvas, x0, y0, x1, y1, radius, @color)
    when 'Rectangle' then PaintBrush.rectangle(canvas, x0, y0, x1, y1, radius, @color)
    when 'Ellipse' then PaintBrush.ellipse(canvas, x0, y0, x1, y1, radius, @color)
    end
  end

  # ---- the text tool: a click places the text, Enter puts it in the picture ----

  def start_typing
    @typing = true
    @typed = +''
    changed_chrome
  end

  def type_text(event)
    case event.name
    when 'enter' then commit_text
    when 'backspace' then @typed.chop!
    else @typed << event.char if event.char.size == 1 && event.char != "\t" && @typed.size < 80
    end
  end

  def commit_text
    return unless @typing

    @typing = false
    return if @typed.empty?

    remember_for_undo
    @image.text(@start_x, @start_y, @typed, @color, TEXT_FONTS[@size])
    changed_chrome
  end

  # the text being typed and its cursor, over the picture
  def draw_typed_text(canvas)
    font = TEXT_FONTS[@size]
    x = AREA_X - @view_x + @start_x
    y = AREA_Y - @view_y + @start_y
    after = canvas.text(x, y, @typed, @color, font)
    canvas.fill(after + 1, y, 2, canvas.font_h(font), UI::FOCUS)
  end

  # ---- undo ----

  def remember_for_undo
    snapshot = Canvas.new(IMAGE_W, IMAGE_H)
    snapshot.draw(@image, 0, 0)
    @undo << snapshot
    @undo.shift while @undo.size > UNDO_STEPS
  end

  def undo
    return if @undo.empty?

    @image = @undo.pop
  end

  def clear_picture
    remember_for_undo
    @image.clear(PAPER)
  end

  # ---- files ----

  # a name no saved picture has: a new drawing must not replace an old one
  def unused_name
    name = 'drawing.paint'
    number = 2
    while RubyOS.files.exist?(name)
      name = "drawing-#{number}.paint"
      number += 1
    end
    name
  end

  def save_file
    commit_text
    return notify_missing_name if file_name.empty?

    @name.text = "#{file_name}.paint" unless file_name.include?('.')
    RubyOS.files[file_name] = PaintFile.encode(@image)
    RubyOS.wm.notify("Saved #{file_name}")
    retitle
  end

  def notify_missing_name
    RubyOS.wm.notify('Type a file name first')
    nil
  end

  def load_file(name)
    text = RubyOS.files[name]
    picture = text ? PaintFile.decode(text) : nil
    unless picture
      RubyOS.wm.notify(text ? "#{name} is not a picture" : "No file called #{name}")
      return
    end
    remember_for_undo
    @image.clear(PAPER)
    @image.draw(picture, 0, 0)
    @name.text = name
    retitle
  end

  def open_file(name)
    load_file(name)
    changed_chrome
  end
end

# The small pictures on Paint's tool buttons.
module PaintIcons
  # the icon of tool, centered on (cx, cy)
  def self.draw(c, tool, cx, cy, color)
    case tool
    when 'Brush' then wave(c, cx, cy, color)
    when 'Line'
      c.line(cx - 10, cy + 7, cx + 10, cy - 7, color)
      c.line(cx - 10, cy + 8, cx + 10, cy - 6, color)
    when 'Rectangle' then c.rrect_line(cx - 11, cy - 8, 22, 16, 2, color)
    when 'Ellipse' then c.rrect_line(cx - 12, cy - 8, 24, 16, 8, color)
    when 'Fill' then c.text_center(cx - 12, cy - 11, 24, 22, '◆', color, Gfx::BOLD)
    when 'Eraser' then c.text_center(cx - 12, cy - 11, 24, 22, '⌫', color, Gfx::BOLD)
    when 'Text' then c.text_center(cx - 12, cy - 11, 24, 22, 'T', color, Gfx::TITLE)
    end
  end

  def self.wave(c, cx, cy, color)
    step = -9
    while step <= 9
      c.circle(cx + step, cy + (Math.sin(step * 0.35) * 5).to_i, 2, color)
      step += 1
    end
  end
end

# Mixes a color from red, green and blue: three sliders in a small panel.
class ColorPicker
  W = 236
  H = 132
  ROW_H = 30
  TRACK_X = 34
  TRACK_W = 150
  CHANNEL_NAMES = %w[R G B].freeze
  CHANNEL_COLORS = [0xFFE5245E, 0xFF3DD68C, 0xFF4C9AFF].freeze

  def initialize
    @open = false
    @x = 0
    @y = 0
    @levels = [0, 0, 0] # red, green, blue: 0..255
    @dragged = -1
  end

  def open? = @open
  def color = Gfx.rgb(@levels[0], @levels[1], @levels[2])

  def open(x, y, color)
    @x = x
    @y = y
    @levels = [(color >> 16) & 255, (color >> 8) & 255, color & 255]
    @open = true
  end

  def close
    @open = false
    @dragged = -1
  end

  def release
    @dragged = -1
  end

  # true when the press was inside the panel; on a slider it sets the level
  def press?(x, y)
    return false unless x >= @x && y >= @y && x < @x + W && y < @y + H

    row = (y - @y - 36) / ROW_H
    @dragged = y >= @y + 36 && row < 3 ? row : -1
    drag?(x)
    true
  end

  # true when a slider moved
  def drag?(x)
    return false if @dragged < 0

    @levels[@dragged] = ((x - @x - TRACK_X) * 255 / TRACK_W).clamp(0, 255)
    true
  end

  def draw(canvas, current)
    canvas.shadow(@x, @y, W, H, 10, 12, 90)
    canvas.rrect(@x, @y, W, H, 10, 0xFF2C2F3C)
    canvas.rrect_line(@x, @y, W, H, 10, Theme::BORDER)
    canvas.text(@x + 14, @y + 10, 'Mix a color', Theme::DIM, Gfx::SMALL)
    canvas.rrect(@x + W - 44, @y + 8, 30, 18, 5, current)
    3.times { |channel| draw_slider(canvas, channel, @y + 36 + (channel * ROW_H)) }
  end

  private

  def draw_slider(canvas, channel, y)
    canvas.text(@x + 14, y + 4, CHANNEL_NAMES[channel], Theme::DIM, Gfx::UI)
    track_x = @x + TRACK_X
    canvas.rrect(track_x, y + 10, TRACK_W, 6, 3, Theme::BORDER)
    level_w = TRACK_W * @levels[channel] / 255
    canvas.rrect(track_x, y + 10, level_w, 6, 3, CHANNEL_COLORS[channel]) if level_w > 0
    canvas.circle(track_x + level_w, y + 13, 7, Theme::TEXT)
    value = @levels[channel].to_s
    canvas.text(@x + W - 14 - canvas.text_w(value, Gfx::SMALL), y + 5, value, Theme::DIM, Gfx::SMALL)
  end
end

# Painting into a Canvas with a round brush. Not anti-aliased: a paint
# program's pixels should be exactly the chosen color, so fill can find them.
module PaintBrush
  # a filled disk, one horizontal run per row
  def self.stamp(canvas, cx, cy, radius, color)
    dy = -radius
    while dy <= radius
      half = Math.sqrt((radius * radius) - (dy * dy) + (radius * 0.8)).to_i
      canvas.fill(cx - half, cy + dy, (2 * half) + 1, 1, color)
      dy += 1
    end
  end

  # disks along the line, close enough to overlap
  def self.stroke(canvas, x0, y0, x1, y1, radius, color)
    distance = [(x1 - x0).abs, (y1 - y0).abs].max
    spacing = [radius / 2, 1].max
    steps = [distance / spacing, 1].max
    step = 0
    while step <= steps
      stamp(canvas, x0 + ((x1 - x0) * step / steps), y0 + ((y1 - y0) * step / steps), radius, color)
      step += 1
    end
  end

  def self.rectangle(canvas, x0, y0, x1, y1, radius, color)
    stroke(canvas, x0, y0, x1, y0, radius, color)
    stroke(canvas, x1, y0, x1, y1, radius, color)
    stroke(canvas, x1, y1, x0, y1, radius, color)
    stroke(canvas, x0, y1, x0, y0, radius, color)
  end

  # the ellipse inside the rectangle from (x0, y0) to (x1, y1), as short strokes
  def self.ellipse(canvas, x0, y0, x1, y1, radius, color)
    center_x = (x0 + x1) / 2.0
    center_y = (y0 + y1) / 2.0
    radius_x = (x1 - x0).abs / 2.0
    radius_y = (y1 - y0).abs / 2.0
    around = 2 * Math::PI * Math.sqrt(((radius_x * radius_x) + (radius_y * radius_y)) / 2)
    segments = [(around / 4).to_i, 12].max
    previous_x = (center_x + radius_x).round
    previous_y = center_y.round
    segment = 1
    while segment <= segments
      angle = 2 * Math::PI * segment / segments
      x = (center_x + (Math.cos(angle) * radius_x)).round
      y = (center_y + (Math.sin(angle) * radius_y)).round
      stroke(canvas, previous_x, previous_y, x, y, radius, color)
      previous_x = x
      previous_y = y
      segment += 1
    end
  end

  # Fills the area of same-colored pixels around (x, y).
  #
  # The numbers are made Integers here, once. With a number of unknown type in
  # the loop, Spinel would work on a copy of the picture's pixels: nothing
  # would ever be filled, and the fill would never end.
  def self.flood_fill(canvas, x, y, color)
    fill_area(canvas, x.to_i, y.to_i, color.to_i)
  end

  # a run of a row at a time, with the rows above and below it queued on a stack
  def self.fill_area(canvas, x, y, color)
    return if x < 0 || y < 0 || x >= canvas.w || y >= canvas.h

    target = canvas.px[(y * canvas.w) + x]
    return if target == color

    stack = [x, y]
    until stack.empty?
      seed_y = stack.pop
      seed_x = stack.pop
      fill_run(canvas, seed_x, seed_y, target, color, stack)
    end
  end

  def self.fill_run(canvas, seed_x, seed_y, target, color, stack)
    pixels = canvas.px
    width = canvas.w
    row = seed_y * width
    return if pixels[row + seed_x] != target

    left = seed_x
    left -= 1 while left > 0 && pixels[row + left - 1] == target
    right = seed_x
    right += 1 while right < width - 1 && pixels[row + right + 1] == target
    paint_run(pixels, row + left, row + right, color)
    queue_runs(canvas, left, right, seed_y - 1, target, stack) if seed_y > 0
    queue_runs(canvas, left, right, seed_y + 1, target, stack) if seed_y < canvas.h - 1
  end

  # @rbs (Array[Integer], Integer, Integer, Integer) -> void
  def self.paint_run(pixels, first, last, color)
    index = first
    while index <= last
      pixels[index] = color
      index += 1
    end
  end

  # one seed for each run of target pixels in row y between left and right
  def self.queue_runs(canvas, left, right, y, target, stack)
    pixels = canvas.px
    row = y * canvas.w
    inside_run = false
    x = left
    while x <= right
      matches = pixels[row + x] == target
      if matches && !inside_run
        stack << x
        stack << y
      end
      inside_run = matches
      x += 1
    end
  end
end

# The picture file: a header line, the size, then one line per row of runs
# "count:RRGGBB"; a row equal to the one above is just "=".
module PaintFile
  HEADER = 'RubyOS paint 1'.freeze
  MAX_SIDE = 2048 # a damaged or hostile size line must not allocate gigabytes

  def self.encode(canvas)
    lines = [HEADER, "#{canvas.w} #{canvas.h}"]
    previous = ''
    canvas.h.times do |y|
      row = encode_row(canvas.px, y * canvas.w, canvas.w)
      lines << (row == previous ? '=' : row)
      previous = row
    end
    "#{lines.join("\n")}\n"
  end

  def self.encode_row(pixels, start, width)
    runs = []
    x = 0
    while x < width
      color = pixels[start + x]
      count = 1
      count += 1 while x + count < width && pixels[start + x + count] == color
      runs << format('%d:%06X', count, color & 0xFFFFFF)
      x += count
    end
    runs.join(' ')
  end

  # a Canvas, or nil when the text is not a picture
  def self.decode(text)
    lines = text.split("\n")
    return nil unless lines[0] == HEADER && lines.size >= 2

    width, height = lines[1].split.map(&:to_i)
    return nil unless width && height && width.between?(1, MAX_SIDE) && height.between?(1, MAX_SIDE)
    return nil if lines.size < height + 2

    canvas = Canvas.new(width, height, Paint::PAPER)
    height.times { |y| decode_row(canvas, y, lines[y + 2]) }
    canvas
  end

  def self.decode_row(canvas, y, line)
    start = y * canvas.w
    if line == '='
      canvas.px[start, canvas.w] = canvas.px[start - canvas.w, canvas.w] if y > 0
      return
    end
    x = 0
    line.split.each do |run|
      count, hex = run.split(':')
      count = count.to_i.clamp(0, canvas.w - x)
      canvas.px.fill(0xFF000000 | hex.to_s.to_i(16), start + x, count)
      x += count
    end
  end
end
