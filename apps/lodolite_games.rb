# Lodolite Games: the launcher for the deterministic game engines ported from
# ldlt-games. Each card opens the game as its own window; the launcher stays
# open so another game can be chosen.
class LodoliteGames < App
  GAME_NAMES = ['Chess', 'Checkers', 'Color Cube', 'Theseus', 'Rock Paper Scissors',
                'Tic-Tac-Toe', 'Byte-Y-Mice'].freeze
  GAME_BLURBS = ['Full rules vs the computer', 'English Draughts with captures',
                 '3×3×3 cube turns and scrambles', 'Shannon’s maze-solving mouse',
                 'Deterministic seeded match', 'Best-of-three local match',
                 'Tick-driven maze chase'].freeze
  UPSTREAM_URL = 'github.com/jpeckenpaugh/ldlt-games'.freeze
  PACKAGE_NAMES = %w[ldlt-chess ldlt-checkers ldlt-color-cube ldlt-theseus
                     ldlt-umpire ldlt-ttt ldlt-bym].freeze

  MARGIN = 18
  GAP = 12
  LIST_GAP = 4
  CARD_MIN_H = 44
  CARD_MAX_H = 90
  LIST_ROW_H = 26
  HEADER_H = 88
  COMPACT_HEADER_H = 34
  FOOTER_H = 28
  COPY_BUTTON_W = 96
  COPY_BUTTON_H = 22

  def title = 'Lodolite Games'
  def icon_glyph = '★'
  def icon_color = 0xFF7C3AED
  def initial_size = [640, 470]

  def initialize
    super
    @focus = 0
    @hover = -1
    @scroll = 0
    @last_opened = ''
    @copy_hot = false
    @copied = false
  end

  def hovered_index = @hover
  def copied? = @copied

  # ---- geometry ----

  def compact? = width < 440 || height < 380
  def margin = width < 320 ? 10 : MARGIN
  def header_h = compact? ? COMPACT_HEADER_H : HEADER_H
  def footer_h = compact? ? 0 : FOOTER_H
  def content_top = header_h
  def content_bottom = height - footer_h - margin
  def content_h = [content_bottom - content_top, 1].max
  def content_w = [width - (2 * margin), 1].max
  def columns = compact? ? 1 : 2
  def gap = compact? ? LIST_GAP : GAP
  def total_rows = (GAME_NAMES.size + columns - 1) / columns

  def card_h
    h = (content_h - ((total_rows - 1) * gap)) / total_rows
    h.clamp(CARD_MIN_H, CARD_MAX_H)
  end

  def row_h = compact? ? LIST_ROW_H : card_h
  def card_w = (content_w - gap) / columns
  def visible_rows = [((content_h + gap) / (row_h + gap)), 1].max
  def max_scroll = [GAME_NAMES.size - visible_rows, 0].max

  def rect_for(index)
    if compact?
      [margin, content_top + ((index - @scroll) * (row_h + gap)), content_w, row_h]
    else
      row = index / columns
      col = index % columns
      [margin + (col * (card_w + gap)), content_top + (row * (row_h + gap)), card_w, row_h]
    end
  end

  def item_at(x, y)
    if compact?
      index = @scroll + ((y - content_top) / (row_h + gap))
      return -1 if index < 0 || index >= GAME_NAMES.size

      UI.inside?(rect_for(index), x, y) ? index : -1
    else
      GAME_NAMES.size.times do |index|
        return index if UI.inside?(rect_for(index), x, y)
      end
      -1
    end
  end

  def copy_button_rect
    [width - margin - COPY_BUTTON_W, height - 25, COPY_BUTTON_W, COPY_BUTTON_H]
  end

  def copy_button_at?(x, y)
    !compact? && UI.inside?(copy_button_rect, x, y)
  end

  # ---- attribution ----

  def badge_label(index) = (index + 1).to_s

  def attribution_text
    lines = ['Lodolite Games: seven deterministic game engines from ldlt-games',
             "Upstream project: https://#{UPSTREAM_URL}",
             "Crates.io packages: #{PACKAGE_NAMES.join(', ')}"]
    lines.join("\n")
  end

  def copy_links
    Clipboard.text = attribution_text
    @copied = true
    invalidate
  end

  def footer_text
    return 'Copied links' if @copied

    if @last_opened.empty?
      'Click a game, or use arrows and Enter  •  1–7 plays  •  C copies links'
    else
      "Opened #{@last_opened}  •  Choose another game or close this window"
    end
  end

  # ---- actions ----

  def launch_game(index)
    return if index < 0 || index >= GAME_NAMES.size

    name = GAME_NAMES[index]
    RubyOS.launch(name)
    @last_opened = name
    @copied = false
    invalidate
  end

  def move_focus(across, down)
    if compact?
      step = down == 0 ? across : down
      @focus = (@focus + step).clamp(0, GAME_NAMES.size - 1)
    else
      col = @focus % columns
      row = @focus / columns
      col = (col + across).clamp(0, columns - 1)
      row = (row + down).clamp(0, total_rows - 1)
      index = (row * columns) + col
      @focus = index >= GAME_NAMES.size ? GAME_NAMES.size - 1 : index
    end
    ensure_visible
    invalidate
  end

  def ensure_visible
    return unless compact?

    visible = visible_rows
    @scroll = @focus if @focus < @scroll
    @scroll = @focus - visible + 1 if @focus >= @scroll + visible
    @scroll = @scroll.clamp(0, max_scroll)
  end

  def scroll_by(delta)
    target = (@scroll + delta).clamp(0, max_scroll)
    return if target == @scroll

    @scroll = target
    invalidate
  end

  # ---- events ----

  def mouse(event)
    case event.kind
    when 'leave' then leave_pointer
    when 'move' then move_pointer(event.x, event.y)
    when 'wheel' then scroll_by(event.wheel)
    when 'down' then press_pointer(event.x, event.y)
    end
  end

  def move_pointer(x, y)
    if x < 0 || y < 0
      leave_pointer
      return
    end
    hover(item_at(x, y))
    update_copy_hot(copy_button_at?(x, y))
  end

  def leave_pointer
    hover(-1)
    update_copy_hot(false)
  end

  def press_pointer(x, y)
    if copy_button_at?(x, y)
      copy_links
    else
      press(item_at(x, y))
    end
  end

  def hover(index)
    return if index == @hover

    @hover = index
    invalidate
  end

  def update_copy_hot(hot)
    return if hot == @copy_hot

    @copy_hot = hot
    invalidate
  end

  def press(index)
    return if index < 0

    @focus = index
    launch_game(index)
  end

  def key(event)
    case event.name
    when 'left' then move_focus(-1, 0)
    when 'right' then move_focus(1, 0)
    when 'up' then move_focus(0, -1)
    when 'down' then move_focus(0, 1)
    when 'enter', 'space' then launch_game(@focus)
    when 'home' then jump_to(0)
    when 'end' then jump_to(GAME_NAMES.size - 1)
    when 'c' then copy_links
    else number_key(event.char)
    end
  end

  def number_key(char)
    return unless char.size == 1 && '1234567'.include?(char)

    index = char.to_i - 1
    @focus = index
    ensure_visible
    launch_game(index)
  end

  def jump_to(index)
    @focus = index
    ensure_visible
    invalidate
  end

  # ---- drawing ----

  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    if compact?
      draw_list(canvas)
    else
      draw_grid(canvas)
    end
    draw_footer(canvas)
  end

  def draw_header(canvas)
    if compact?
      canvas.text(margin, 8, 'Lodolite Games', Theme::TEXT, Gfx::BOLD)
      draw_compact_hint(canvas)
    else
      canvas.text(margin, 8, 'Lodolite Games', Theme::TEXT, Gfx::TITLE)
      canvas.text(margin, 36, 'Seven deterministic game engines from ldlt-games, ported to RubyOS',
                  Theme::DIM, Gfx::SMALL)
      canvas.text(margin, 51, "Upstream: #{UPSTREAM_URL}", Theme::DIM, Gfx::SMALL)
      crates = "Crates: #{PACKAGE_NAMES.join(', ')}"
      UI.text_fit(canvas, margin, 66, crates, content_w, Theme::FAINT, Gfx::SMALL)
    end
  end

  def draw_compact_hint(canvas)
    return if width < 320

    hint = 'C: copy links'
    hint_w = canvas.text_w(hint, Gfx::SMALL)
    canvas.text(width - margin - hint_w, 10, hint, Theme::FAINT, Gfx::SMALL)
  end

  def draw_grid(canvas)
    GAME_NAMES.size.times { |index| draw_card(canvas, index) }
  end

  def draw_card(canvas, index)
    x, y, w, h = rect_for(index)
    lit = [@hover, @focus].include?(index)
    top = y - card_lift(index)
    color = card_color(index)
    canvas.rrect(x, top, w, h, 10, color)
    canvas.rrect_line(x, top, w, h, 10, card_border(index, lit))
    draw_edge(canvas, x + 1, top + 10, 3, h - 20, 1, index == @hover ? Theme::ACCENT2 : Theme.accent) if lit
    draw_game_icon(canvas, index, x + 12, top + ((h - 42) / 2), 42)
    draw_badge(canvas, index, x + w - 16, top + 16, 9, lit)
    text_x = x + 66
    canvas.text(text_x, top + 13, GAME_NAMES[index], Theme::TEXT, Gfx::BOLD)
    UI.text_fit(canvas, text_x, top + 35, GAME_BLURBS[index], w - 88, Theme::DIM, Gfx::SMALL) if h >= 58
    UI.focus_ring(canvas, x - 2, top - 2, w + 4, h + 4, 12) if index == @focus
  end

  def card_lift(index)
    return 2 if index == @hover
    return 1 if index == @focus

    0
  end

  def card_color(index)
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.09) if index == @hover
    color = Gfx.mix(color, Theme.accent, 0.08) if index == @focus && index != @hover
    color
  end

  def card_border(index, lit)
    border = Theme::BORDER
    border = Gfx.mix(border, Theme::TEXT, index == @hover ? 0.38 : 0.22) if lit
    border = Gfx.mix(border, Theme::TEXT, 0.28) if index == @focus && index != @hover
    border = Gfx.mix(border, Theme.accent, 0.45) if index == @focus
    border
  end

  def draw_edge(canvas, x, y, w, h, radius, color)
    return if h <= 0

    canvas.rrect(x, y, w, h, radius, color)
  end

  def draw_badge(canvas, index, cx, cy, radius, lit)
    canvas.circle(cx, cy, radius, lit ? Theme.accent : Theme::TITLE_OFF)
    label = badge_label(index)
    color = lit ? Theme::TEXT : Theme::DIM
    canvas.text_center(cx - radius, cy - radius, radius * 2, radius * 2, label, color, Gfx::SMALL)
  end

  def draw_list(canvas)
    canvas.clip(margin, content_top, content_w, content_h)
    last = [@scroll + visible_rows, GAME_NAMES.size].min
    index = @scroll
    while index < last
      draw_row(canvas, index)
      index += 1
    end
    canvas.noclip
    UI.scrollbar(canvas, margin + content_w - 8, content_top, 8, content_h, @scroll, visible_rows,
                 GAME_NAMES.size)
  end

  def draw_row(canvas, index)
    x, y, w, h = rect_for(index)
    lit = [@hover, @focus].include?(index)
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.09) if index == @hover
    color = Gfx.mix(color, Theme.accent, 0.08) if index == @focus && index != @hover
    canvas.rrect(x, y, w, h, 7, color)
    canvas.rrect_line(x, y, w, h, 7, card_border(index, lit))
    draw_edge(canvas, x + 1, y + 4, 2, h - 8, 1, index == @hover ? Theme::ACCENT2 : Theme.accent) if lit
    draw_game_icon(canvas, index, x + 6, y + 3, 20)
    draw_badge(canvas, index, x + w - 16, y + (h / 2), 8, lit)
    UI.text_fit(canvas, x + 32, y + 5, GAME_NAMES[index], w - 58, Theme::TEXT, Gfx::SMALL)
    UI.focus_ring(canvas, x - 1, y - 1, w + 2, h + 2, 8) if index == @focus
  end

  # Each game gets its own small Canvas drawing instead of a generic glyph, so
  # the cards stay recognisable even at compact-row size (20 px).
  def draw_game_icon(canvas, index, x, y, size)
    case index
    when 0 then draw_chess_icon(canvas, x, y, size)
    when 1 then draw_checkers_icon(canvas, x, y, size)
    when 2 then draw_color_cube_icon(canvas, x, y, size)
    when 3 then draw_theseus_icon(canvas, x, y, size)
    when 4 then draw_rps_icon(canvas, x, y, size)
    when 5 then draw_ttt_icon(canvas, x, y, size)
    when 6 then draw_bym_icon(canvas, x, y, size)
    end
  end

  def draw_icon_tile(canvas, x, y, size, color)
    canvas.rrect(x, y, size, size, [size / 5, 3].max, color)
  end

  def draw_chess_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF2B2A4A)
    cx = x + (size / 2)
    cream = 0xFFF3E9D2
    base = y + ((size * 70) / 100)
    canvas.rrect(cx - ((size * 27) / 100), base, (size * 54) / 100, (size * 13) / 100,
                 (size * 5) / 100, 0xFFD8C7A8)
    canvas.tri(cx - ((size * 17) / 100), base, cx + ((size * 17) / 100), base,
               cx, y + ((size * 34) / 100), cream)
    canvas.circle(cx, y + ((size * 27) / 100), [((size * 13) / 100), 2].max, cream)
    canvas.fill(cx - ((size * 14) / 100), y + ((size * 64) / 100), (size * 28) / 100,
                [size / 18, 1].max, cream)
  end

  def draw_checkers_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF1F4D46)
    cx = x + (size / 2)
    radius = [((size * 20) / 100), 3].max
    rim = 0xFF15161F
    draw_disc(canvas, cx, y + ((size * 70) / 100), radius, 0xFF8F2A3C, rim)
    draw_disc(canvas, cx, y + ((size * 56) / 100), radius, 0xFFC93C52, rim)
    draw_disc(canvas, cx, y + ((size * 42) / 100), radius, 0xFFEF5A6F, rim)
    canvas.circle(cx, y + ((size * 42) / 100), [radius / 2, 1].max, 0xFFF7A3AE)
  end

  def draw_disc(canvas, cx, cy, radius, color, rim)
    canvas.circle(cx, cy, radius, rim)
    canvas.circle(cx, cy, [radius - [radius / 6, 1].max, 1].max, color)
  end

  def draw_color_cube_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF23243A)
    cx = x + (size / 2)
    lx = x + ((size * 18) / 100)
    rx = x + ((size * 82) / 100)
    ty = y + ((size * 33) / 100)
    mid = y + ((size * 48) / 100)
    by = y + ((size * 70) / 100)
    bottom = y + ((size * 85) / 100)
    top = y + ((size * 15) / 100)
    canvas.tri(cx, top, rx, ty, cx, mid, 0xFFFFD166)
    canvas.tri(cx, top, cx, mid, lx, ty, 0xFFFFE29A)
    canvas.tri(lx, ty, cx, mid, lx, by, 0xFF3DD68C)
    canvas.tri(cx, mid, cx, bottom, lx, by, 0xFF2BB673)
    canvas.tri(cx, mid, rx, ty, rx, by, 0xFFE5245E)
    canvas.tri(cx, mid, rx, by, cx, bottom, 0xFFC41D4F)
  end

  def draw_theseus_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF35305E)
    cx = x + ((size * 41) / 100)
    cy = y + ((size * 56) / 100)
    radius = [((size * 20) / 100), 3].max
    draw_mouse_head(canvas, cx, cy, radius, 0xFFF1E7D0)
    draw_cheese(canvas, x + ((size * 68) / 100), y + ((size * 52) / 100),
                x + ((size * 92) / 100), y + ((size * 82) / 100))
    canvas.circle(x + ((size * 83) / 100), y + ((size * 73) / 100),
                  [((size * 6) / 100), 1].max, 0xFFE39B2D)
  end

  def draw_mouse_head(canvas, cx, cy, radius, fur)
    ear = [((radius * 62) / 100), 2].max
    ear_x = (radius * 72) / 100
    ear_y = (radius * 66) / 100
    inner = [ear / 2, 1].max
    canvas.circle(cx - ear_x, cy - ear_y, ear, fur)
    canvas.circle(cx + ear_x, cy - ear_y, ear, fur)
    canvas.circle(cx - ear_x, cy - ear_y, inner, 0xFFF59BB0)
    canvas.circle(cx + ear_x, cy - ear_y, inner, 0xFFF59BB0)
    canvas.circle(cx, cy, radius, fur)
    eye = [radius / 5, 1].max
    canvas.circle(cx - ((radius * 38) / 100), cy - ((radius * 12) / 100), eye, 0xFF2B2438)
    canvas.circle(cx + ((radius * 38) / 100), cy - ((radius * 12) / 100), eye, 0xFF2B2438)
    canvas.circle(cx, cy + ((radius * 34) / 100), [radius / 4, 1].max, 0xFFF59BB0)
  end

  def draw_cheese(canvas, left, top, right, bottom)
    canvas.tri(left, bottom, right, bottom, right, top, 0xFFFFC145)
  end

  def draw_rps_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF264653)
    cy = y + ((size * 52) / 100)
    canvas.circle(x + ((size * 22) / 100), cy, [((size * 13) / 100), 2].max, 0xFFF4A261)
    canvas.rrect(x + ((size * 38) / 100), y + ((size * 37) / 100), (size * 24) / 100,
                 (size * 30) / 100, [size / 20, 1].max, 0xFFA8DADC)
    sx = x + ((size * 78) / 100)
    top = y + ((size * 36) / 100)
    bottom = y + ((size * 68) / 100)
    spread = (size * 12) / 100
    canvas.line(sx - spread, top, sx + spread, bottom, 0xFFE9C46A)
    canvas.line(sx + spread, top, sx - spread, bottom, 0xFFE9C46A)
  end

  def draw_ttt_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF2B2438)
    draw_ttt_grid(canvas, x, y, size)
    pink = 0xFFEF5A6F
    draw_x_mark(canvas, x + ((size * 23) / 100), y + ((size * 23) / 100),
                x + ((size * 36) / 100), y + ((size * 36) / 100), pink)
    draw_o_mark(canvas, x + (size / 2), y + (size / 2), size)
    draw_x_mark(canvas, x + ((size * 64) / 100), y + ((size * 64) / 100),
                x + ((size * 77) / 100), y + ((size * 77) / 100), pink)
  end

  def draw_ttt_grid(canvas, x, y, size)
    thickness = [size / 20, 1].max
    left = x + ((size * 20) / 100)
    span = (size * 60) / 100
    top = y + ((size * 20) / 100)
    grid = 0xFF5A5F73
    canvas.fill(left + ((size * 20) / 100) - (thickness / 2), top, thickness, span, grid)
    canvas.fill(left + ((size * 40) / 100) - (thickness / 2), top, thickness, span, grid)
    canvas.fill(left, top + ((size * 20) / 100) - (thickness / 2), span, thickness, grid)
    canvas.fill(left, top + ((size * 40) / 100) - (thickness / 2), span, thickness, grid)
  end

  def draw_x_mark(canvas, x0, y0, x1, y1, color)
    canvas.line(x0, y0, x1, y1, color)
    canvas.line(x1, y0, x0, y1, color)
  end

  def draw_o_mark(canvas, cx, cy, size)
    outer = [((size * 8) / 100), 2].max
    ring = [size / 20, 1].max
    canvas.circle(cx, cy, outer, 0xFF6EC6FF)
    canvas.circle(cx, cy, [outer - ring, 1].max, 0xFF2B2438)
  end

  def draw_bym_icon(canvas, x, y, size)
    draw_icon_tile(canvas, x, y, size, 0xFF23395B)
    cx = x + ((size * 30) / 100)
    cy = y + ((size * 58) / 100)
    radius = [((size * 18) / 100), 3].max
    canvas.line(x + ((size * 13) / 100), y + ((size * 72) / 100),
                x + ((size * 4) / 100), y + ((size * 64) / 100), 0xFFF59BB0)
    draw_mouse_head(canvas, cx, cy, radius, 0xFFD7DCEA)
    draw_cheese(canvas, x + ((size * 53) / 100), y + ((size * 43) / 100),
                x + ((size * 92) / 100), y + ((size * 82) / 100))
    canvas.circle(x + ((size * 73) / 100), y + ((size * 73) / 100),
                  [((size * 6) / 100), 1].max, 0xFFE39B2D)
    canvas.circle(x + ((size * 85) / 100), y + ((size * 62) / 100),
                  [((size * 5) / 100), 1].max, 0xFFE39B2D)
  end

  def draw_footer(canvas)
    return if compact?

    color = @copied ? Theme::GREEN : Theme::DIM
    bx, by, bw, bh = copy_button_rect
    UI.text_fit(canvas, margin, height - 23, footer_text, bx - margin - 12, color, Gfx::SMALL)
    canvas.button(bx, by, bw, bh, 'Copy links', hot: @copy_hot)
    canvas.rrect_line(bx, by, bw, bh, 7, Theme::BORDER)
  end
end
