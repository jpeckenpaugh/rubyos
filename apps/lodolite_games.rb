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

  MARGIN = 18
  GAP = 12
  LIST_GAP = 4
  CARD_MIN_H = 44
  CARD_MAX_H = 90
  LIST_ROW_H = 26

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
  end

  # ---- geometry ----

  def compact? = width < 440 || height < 380
  def margin = width < 320 ? 10 : MARGIN
  def header_h = compact? ? 34 : 76
  def footer_h = compact? ? 0 : 28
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

  # ---- actions ----

  def launch_game(index)
    return if index < 0 || index >= GAME_NAMES.size

    name = GAME_NAMES[index]
    RubyOS.launch(name)
    @last_opened = name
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
    when 'leave' then hover(-1)
    when 'move'
      x = event.x
      y = event.y
      hover(x < 0 || y < 0 ? -1 : item_at(x, y))
    when 'wheel' then scroll_by(event.wheel)
    when 'down' then press(item_at(event.x, event.y))
    end
  end

  def hover(index)
    return if index == @hover

    @hover = index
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
    else
      canvas.text(margin, margin, 'Lodolite Games', Theme::TEXT, Gfx::TITLE)
      canvas.text(margin, margin + 30, 'Seven deterministic game engines from ldlt-games, ported to RubyOS',
                  Theme::DIM, Gfx::SMALL)
    end
  end

  def draw_grid(canvas)
    GAME_NAMES.size.times { |index| draw_card(canvas, index) }
  end

  def draw_card(canvas, index)
    x, y, w, h = rect_for(index)
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.08) if index == @hover
    canvas.rrect(x, y, w, h, 10, color)
    canvas.rrect_line(x, y, w, h, 10, Theme::BORDER)
    draw_game_icon(canvas, index, x + 12, y + ((h - 42) / 2), 42)
    text_x = x + 66
    canvas.text(text_x, y + 13, GAME_NAMES[index], Theme::TEXT, Gfx::BOLD)
    UI.text_fit(canvas, text_x, y + 35, GAME_BLURBS[index], w - 78, Theme::DIM, Gfx::SMALL) if h >= 58
    UI.focus_ring(canvas, x - 2, y - 2, w + 4, h + 4, 12) if index == @focus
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
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.08) if index == @hover
    canvas.rrect(x, y, w, h, 7, color)
    draw_game_icon(canvas, index, x + 6, y + 3, 20)
    UI.text_fit(canvas, x + 32, y + 5, GAME_NAMES[index], w - 38, Theme::TEXT, Gfx::SMALL)
    UI.focus_ring(canvas, x - 1, y - 1, w + 2, h + 2, 8) if index == @focus
  end

  def draw_game_icon(canvas, index, x, y, size)
    app = RubyOS.sample(GAME_NAMES[index])
    return unless app

    WM.draw_icon(canvas, x, y, size, app.icon_color, app.icon_glyph)
  end

  def draw_footer(canvas)
    return if compact?

    text = if @last_opened.empty?
             'Click a game, or use arrows and Enter  •  1–7 plays directly'
           else
             "Opened #{@last_opened}  •  Choose another game or close this window"
           end
    UI.text_fit(canvas, margin, height - 23, text, content_w, Theme::DIM, Gfx::SMALL)
  end
end
