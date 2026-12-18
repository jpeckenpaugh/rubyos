require_relative '../lib/fade'
require_relative '../lib/lodolite_gem'

# Lodolite Games: the launcher for the deterministic game engines ported from
# ldlt-games. Each card opens the game as its own window; the launcher stays
# open so another game can be chosen.

# The Info panel of the Lodolite Games launcher: its data, geometry, drawing
# and small pointer/scroll state. LodoliteGames routes input to it.
class LodoliteInfoPanel
  LINK_LABELS = ['Lodolite website', 'GitHub profile', 'Crates.io packages'].freeze
  LINK_URLS = ['https://lodolite.net/',
               'https://github.com/jpeckenpaugh/',
               'https://crates.io/users/jpeckenpaugh'].freeze
  PACKAGE_NAMES = %w[ldlt-chess ldlt-checkers ldlt-color-cube ldlt-theseus
                     ldlt-umpire ldlt-ttt ldlt-bym].freeze
  DESCRIPTION = 'Lodolite Games is a launcher for seven deterministic game engines ' \
                'ported from ldlt-games to Ruby and RubyOS.'.freeze
  ATTRIBUTION_NOTE = 'Ported from ldlt-games; Copyright (c) 2026 Jarad Peckenpaugh. ' \
                     'ldlt-chess, ldlt-checkers, ldlt-umpire, ldlt-ttt and ldlt-bym ' \
                     'are MIT licensed. ldlt-color-cube and ldlt-theseus are ' \
                     'dual-licensed MIT OR Apache-2.0; these Ruby ports use the MIT ' \
                     'terms. See each crate’s LICENSE for the full notices.'.freeze
  LINK_INTRO = 'Explore Lodolite and its packages:'.freeze
  LINK_NOTE = 'In the browser, links open in a new tab; elsewhere the link is copied to the clipboard.'.freeze
  KEY_NOTE = 'Tab or ← → choose a link • Enter/Space or 1–3 opens • ↑↓ PgUp PgDn scroll • C copies links'.freeze
  ATTRIBUTION_HEADING = 'Crates & licenses'.freeze

  INFO_BUTTON_W = 54
  INFO_BUTTON_H = 22
  COMPACT_INFO_W = 42
  COMPACT_INFO_H = 18
  COPY_BUTTON_W = 108
  COPY_BUTTON_H = 26
  COMPACT_COPY_W = 82
  COMPACT_COPY_H = 20
  PANEL_MAX_W = 540
  PANEL_MAX_H = 390
  PANEL_PAD = 22
  COMPACT_PANEL_PAD = 8
  PANEL_TITLE_H = 28
  COMPACT_TITLE_H = 16
  PANEL_LINE_H = 16
  COMPACT_LINE_H = 11

  attr_reader :scroll, :focus, :status, :link_rects

  def initialize(app)
    @app = app
    @open = false
    @hot = false
    @down = false
    @copy_hot = false
    @copy_down = false
    @copied = false
    @focus = 0
    @hot_link = -1
    @status = ''
    @link_rects = empty_link_rects
    @scroll = 0
    @max_scroll = 0
  end

  def empty_link_rects
    rects = []
    index = 0
    while index < LINK_LABELS.size
      rects << [0, 0, 0, 0]
      index += 1
    end
    rects
  end

  def open? = @open
  def hot? = @hot
  def copy_hot? = @copy_hot
  def link_hot? = @hot_link
  def pressed? = @down
  def copy_pressed? = @copy_down
  def copied? = @copied

  def open
    @open = true
    @scroll = 0
    @copied = false
    @focus = 0
    @hot_link = -1
    @status = ''
    @link_rects = empty_link_rects
    @copy_hot = false
    @copy_down = false
    @app.invalidate
  end

  def close
    @open = false
    @hot = false
    @down = false
    @copy_hot = false
    @copy_down = false
    @focus = 0
    @hot_link = -1
    @status = ''
    @link_rects = empty_link_rects
    @scroll = 0
    @app.invalidate
  end

  def press_info
    @down = true
    open
  end

  def press_copy
    @copy_down = true
    copy_links
  end

  def press_link(index)
    activate_link(index)
  end

  def activate_link(index)
    return if index < 0 || index >= LINK_URLS.size

    @focus = index
    @status = open_external_link(LINK_URLS[index]).to_s
    @copied = false
    @app.invalidate
  end

  def open_external_link(url)
    if defined?(RubyOS)
      RubyOS.open_url(url)
    else
      Clipboard.text = url
      "Link copied: #{url}"
    end
  end

  def press_panel?(x, y)
    if copy_button_at?(x, y)
      press_copy
      return false
    end
    link = link_at(x, y)
    if link >= 0
      press_link(link)
      return false
    end
    !UI.inside?(panel_rect, x, y)
  end

  def link_at(x, y)
    return -1 unless @open
    return -1 if y < body_top || y >= body_top + body_h

    index = 0
    while index < @link_rects.size
      return index if UI.inside?(@link_rects[index], x, y)

      index += 1
    end
    -1
  end

  def move_link_focus(step)
    @focus = (@focus + step) % LINK_LABELS.size
    @app.invalidate
  end

  def scroll_unit = @app.compact? ? 24 : 28
  def scroll_page = [body_h, scroll_unit].max

  def handle_key(event)
    case event.name
    when 'tab' then move_link_focus(event.shift ? -1 : 1)
    when 'left' then move_link_focus(-1)
    when 'right' then move_link_focus(1)
    when 'c' then copy_links
    when 'up' then scroll_by(-scroll_unit)
    when 'down' then scroll_by(scroll_unit)
    when 'pgdn', 'pagedown' then scroll_by(scroll_page)
    when 'pgup', 'pageup' then scroll_by(-scroll_page)
    when 'home' then scroll_top
    when 'end' then scroll_bottom
    when 'enter', 'space' then activate_link(@focus)
    when '1' then activate_link(0)
    when '2' then activate_link(1)
    when '3' then activate_link(2)
    end
    nil
  end

  def footer_text(last_opened)
    if last_opened.empty?
      'Click a game, or use arrows and Enter  •  1–7 plays  •  I info'
    else
      "Opened #{last_opened}  •  Choose another game or close this window"
    end
  end

  def clear_pressed
    return unless @down || @copy_down

    @down = false
    @copy_down = false
    @app.invalidate
  end

  def leave
    update_info_hot(false)
    update_copy_hot(false)
    update_link_hot(-1)
    clear_pressed
  end

  def update_pointer_hot(x, y)
    update_info_hot(info_button_at?(x, y))
    copying = @open ? copy_button_at?(x, y) : false
    update_copy_hot(copying)
    update_link_hot(@open && !copying ? link_at(x, y) : -1)
  end

  def clear_copied
    return unless @copied

    @copied = false
    @app.invalidate
  end

  def update_info_hot(hot)
    return if hot == @hot

    @hot = hot
    @app.invalidate
  end

  def update_copy_hot(hot)
    return if hot == @copy_hot

    @copy_hot = hot
    @app.invalidate
  end

  def update_link_hot(hot)
    return if hot == @hot_link

    @hot_link = hot
    @app.invalidate
  end

  def scroll_by(delta)
    target = (@scroll + delta).clamp(0, @max_scroll)
    return if target == @scroll

    @scroll = target
    @app.invalidate
  end

  def scroll_top = scroll_by(-@scroll)
  def scroll_bottom = scroll_by(@max_scroll)

  # ---- geometry ----

  def info_button_rect
    if @app.compact?
      [@app.width - @app.margin - COMPACT_INFO_W, 8, COMPACT_INFO_W, COMPACT_INFO_H]
    else
      [@app.width - @app.margin - INFO_BUTTON_W, @app.height - 25, INFO_BUTTON_W, INFO_BUTTON_H]
    end
  end

  def info_button_at?(x, y) = UI.inside?(info_button_rect, x, y)

  def panel_rect
    pad = @app.compact? ? 8 : 28
    w = [@app.width - (2 * pad), PANEL_MAX_W].min.clamp(1, @app.width)
    h = [@app.height - (2 * pad), PANEL_MAX_H].min.clamp(1, @app.height)
    [(@app.width - w) / 2, (@app.height - h) / 2, w, h]
  end

  def panel_pad = @app.compact? ? COMPACT_PANEL_PAD : PANEL_PAD
  def panel_title_h = @app.compact? ? COMPACT_TITLE_H : PANEL_TITLE_H
  def panel_line_h = @app.compact? ? COMPACT_LINE_H : PANEL_LINE_H

  def copy_rect
    x, y, w, h = panel_rect
    bw = @app.compact? ? COMPACT_COPY_W : COPY_BUTTON_W
    bh = @app.compact? ? COMPACT_COPY_H : COPY_BUTTON_H
    [x + w - panel_pad - bw, y + h - panel_pad - bh, bw, bh]
  end

  def copy_button_at?(x, y)
    @open && UI.inside?(copy_rect, x, y)
  end

  def body_top = panel_rect[1] + panel_pad + panel_title_h

  def body_h
    [copy_rect[1] - 8 - body_top, 1].max
  end

  def body_w
    panel_rect[2] - (2 * panel_pad) - 10
  end

  def line_h = @app.compact? ? 13 : 15
  def heading_h = @app.compact? ? 14 : 18
  def flow_gap = @app.compact? ? 6 : 10
  def link_row_h = @app.compact? ? 22 : 30

  # ---- attribution ----

  def info_lines
    [DESCRIPTION,
     "Website: #{LINK_URLS[0]}",
     "GitHub: #{LINK_URLS[1]}",
     "Crates.io: #{LINK_URLS[2]}",
     "Crates.io packages: #{PACKAGE_NAMES.join(', ')}",
     ATTRIBUTION_NOTE]
  end

  def attribution_text
    info_lines.join("\n\n")
  end

  def copy_links
    Clipboard.text = attribution_text
    @copied = true
    @status = ''
    @app.invalidate
  end

  # ---- drawing ----

  def draw_info_button(canvas, focused)
    draw_button(canvas, info_button_rect, 'Info', @hot, @down, focused)
  end

  def draw(canvas)
    canvas.fill(0, 0, @app.width, @app.height, 0x99000000)
    x, y, w, h = panel_rect
    canvas.shadow(x, y, w, h, 12, 18, 140)
    canvas.rrect(x, y, w, h, 12, Theme::PANEL)
    canvas.rrect_line(x, y, w, h, 12, 0x30FFFFFF)
    tx = x + panel_pad
    ty = y + panel_pad
    room = w - (2 * panel_pad) - (@app.compact? ? COMPACT_INFO_W + 6 : 0)
    font = @app.compact? ? Gfx::SMALL : Gfx::BOLD
    UI.text_fit(canvas, tx, ty, 'About Lodolite Games', room, Theme::TEXT, font)
    draw_body(canvas)
    draw_controls(canvas)
  end

  def draw_body(canvas)
    x = panel_rect[0]
    w = panel_rect[2]
    inner = w - (2 * panel_pad)
    left = x + panel_pad
    top = body_top
    content_h = flow_content(canvas, left, top, body_w, false)
    @max_scroll = [content_h - body_h, 0].max
    @scroll = @scroll.clamp(0, @max_scroll)
    @link_rects = empty_link_rects
    canvas.clip(left, top - 2, inner, body_h + 4)
    flow_content(canvas, left, top - @scroll, body_w, true)
    canvas.noclip
    UI.scrollbar(canvas, left, top, inner, body_h, @scroll, body_h, [content_h, 1].max)
  end

  # Draws (or just measures, when draw is false) the scrollable body and
  # returns its full height in pixels.
  def flow_content(canvas, left, y, room, draw)
    top = y
    y = flow_paragraph(canvas, left, y, room, DESCRIPTION, Theme::DIM, draw)
    y += flow_gap
    y = flow_heading(canvas, left, y, room, 'Links', draw)
    y = flow_paragraph(canvas, left, y, room, LINK_INTRO, Theme::TEXT, draw)
    y = flow_links(canvas, left, y, room, draw)
    y = flow_paragraph(canvas, left, y, room, LINK_NOTE, Theme::FAINT, draw)
    y = flow_paragraph(canvas, left, y, room, KEY_NOTE, Theme::FAINT, draw)
    y += flow_gap
    y = flow_heading(canvas, left, y, room, ATTRIBUTION_HEADING, draw)
    y = flow_paragraph(canvas, left, y, room,
                       "Crates.io packages: #{PACKAGE_NAMES.join(', ')}", Theme::DIM, draw)
    y = flow_paragraph(canvas, left, y, room, ATTRIBUTION_NOTE, Theme::DIM, draw)
    y - top
  end

  def flow_heading(canvas, left, y, room, text, draw)
    font = @app.compact? ? Gfx::SMALL : Gfx::BOLD
    lines = wrap_lines(canvas, text, room, font)
    draw_lines(canvas, left, y, lines, heading_h, Theme::TEXT, font) if draw
    y + (lines.size * heading_h) + 1
  end

  def flow_paragraph(canvas, left, y, room, text, color, draw)
    lines = wrap_lines(canvas, text, room, Gfx::SMALL)
    draw_lines(canvas, left, y, lines, line_h, color, Gfx::SMALL) if draw
    y + (lines.size * line_h)
  end

  def draw_lines(canvas, left, top, lines, step, color, font)
    index = 0
    while index < lines.size
      canvas.text(left, top + (index * step), lines[index], color, font)
      index += 1
    end
  end

  def flow_links(canvas, left, y, room, draw)
    row_h = link_row_h
    index = 0
    while index < LINK_LABELS.size
      if draw
        @link_rects[index] = [left, y, room, row_h]
        draw_link_row(canvas, left, y, room, row_h, index)
      end
      y += row_h + 3
      y = flow_paragraph(canvas, left + 2, y, room - 4, LINK_URLS[index], Theme::FAINT, draw)
      y += flow_gap + 2
      index += 1
    end
    y
  end

  def draw_link_row(canvas, x, y, w, h, index)
    radius = @app.compact? ? 6 : 8
    focused = @focus == index
    hot = @hot_link == index
    fill = Theme::FIELD
    fill = Gfx.mix(fill, 0xFFFFFFFF, 0.10) if hot
    fill = Gfx.mix(fill, Theme.accent, 0.16) if focused && !hot
    canvas.rrect(x, y, w, h, radius, fill)
    border = if focused
               Theme.accent
             elsif hot
               Gfx.mix(Theme::BORDER, Theme::TEXT, 0.35)
             else
               Theme::BORDER
             end
    canvas.rrect_line(x, y, w, h, radius, border)
    UI.focus_ring(canvas, x, y, w, h, radius) if focused
    font = @app.compact? ? Gfx::SMALL : Gfx::BOLD
    label = "#{index + 1}  #{LINK_LABELS[index]}  ↗"
    ty = y + ((h - (@app.compact? ? 13 : 17)) / 2)
    UI.text_fit(canvas, x + (@app.compact? ? 8 : 12), ty, label, w - 24, Theme::TEXT, font)
  end

  # UI.wrap_to breaks at spaces only; this also splits a long URL so nothing
  # is ever wider than room.
  def wrap_lines(canvas, text, room, font)
    wrapped = UI.wrap_to(canvas, text, room, font)
    lines = []
    index = 0
    while index < wrapped.size
      row = wrapped[index]
      if canvas.text_w(row, font) <= room
        lines << row
      else
        split_long_row(canvas, row, room, font, lines)
      end
      index += 1
    end
    lines
  end

  def split_long_row(canvas, row, room, font, lines)
    rest = row
    while rest.length > 1 && canvas.text_w(rest, font) > room
      cut = 1
      cut += 1 while cut < rest.length && canvas.text_w(rest[0, cut + 1], font) <= room
      lines << rest[0, cut]
      rest = rest[cut, rest.length - cut]
    end
    lines << rest unless rest.empty?
  end

  def draw_controls(canvas)
    bx, by, _bw, bh = copy_rect
    left = panel_rect[0] + panel_pad
    room = bx - left - 8
    status = controls_status
    active = @copied || !@status.empty?
    color = active ? Theme::GREEN : Theme::FAINT
    UI.text_fit(canvas, left, by + ((bh - 12) / 2), status, room, color, Gfx::SMALL) if room > 12
    draw_button(canvas, copy_rect, 'Copy links', @copy_hot, @copy_down, true)
  end

  def controls_status
    return 'Copied links' if @copied
    return @status unless @status.empty?

    '1–3 open links • C copies links'
  end

  def draw_button(canvas, rect, label, hot, down, focused)
    x, y, w, h = rect
    fill = Theme::PANEL
    fill = Gfx.mix(fill, 0xFFFFFFFF, 0.12) if hot && !down
    fill = Gfx.mix(fill, 0xFF000000, 0.2) if down
    canvas.rrect(x, y, w, h, 7, fill)
    canvas.rrect_line(x, y, w, h, 7, down ? Theme.accent : Theme::BORDER)
    UI.focus_ring(canvas, x, y, w, h, 7) if focused
    font = @app.compact? ? Gfx::SMALL : Gfx::UI
    canvas.text_center(x, y, w, h, label, Theme::TEXT, font)
  end
end

module LodoliteGemHost
  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    if compact?
      draw_list(canvas)
    else
      draw_grid(canvas)
    end
    draw_footer(canvas)
    cover_footer(canvas)
    return unless @info.open?

    @info.draw(canvas)
    draw_info_button(canvas)
  end

  def draw_header(canvas)
    if compact?
      canvas.text(margin, 8, 'Lodolite Games', Theme::TEXT, Gfx::BOLD)
    else
      canvas.text(margin, 8, 'Lodolite Games', Theme::TEXT, Gfx::TITLE)
      canvas.text(margin, 36, 'Seven deterministic game engines, ported to RubyOS',
                  Theme::DIM, Gfx::SMALL)
      draw_gem(canvas)
    end
    cover_title(canvas)
    draw_info_button(canvas)
  end

  def tick
    now = Port.ticks
    intro_changed = @intro.tick?(now, LodoliteGames::INTRO_TICKS)
    gem_changed = @gem_intro.active? ? @gem_intro.tick?(now) : false
    invalidate if intro_changed || gem_changed
  end

  def cover_title(canvas)
    room = width - (compact? ? 50 : LodoliteGames::GEM_SIZE + 10)
    progress = @intro.progress(Port.ticks, 0, LodoliteGames::TITLE_FADE)
    @intro.cover(canvas, 0, 0, room, 54, progress, Theme::WINDOW)
  end

  def cover_card(canvas, index)
    x, y, w, h = rect_for(index)
    delay = LodoliteGames::CARD_DELAY + (index * LodoliteGames::CARD_STAGGER)
    progress = @intro.progress(Port.ticks, delay, LodoliteGames::CARD_FADE)
    @intro.cover(canvas, x - 4, y - 4, w + 8, h + 8, progress, Theme::WINDOW)
  end

  def cover_footer(canvas)
    return if compact?

    progress = @intro.progress(Port.ticks, LodoliteGames::FOOTER_DELAY, LodoliteGames::FOOTER_FADE)
    @intro.cover(canvas, 0, height - footer_h, width, footer_h, progress, Theme::WINDOW)
  end

  def draw_gem(canvas)
    x = width - margin - LodoliteGames::GEM_SIZE
    y = (header_h - LodoliteGames::GEM_SIZE) / 2
    @gem_intro.draw(canvas, x, y, LodoliteGames::GEM_SIZE, Port.ticks)
  end

  def draw_footer(canvas)
    return if compact?

    color = copied? ? Theme::GREEN : Theme::DIM
    bx = info_button_rect[0]
    UI.text_fit(canvas, margin, height - 23, footer_text, bx - margin - 12, color, Gfx::SMALL)
  end

  def draw_info_button(canvas)
    @info.draw_info_button(canvas, info_focused?)
  end
end

class LodoliteGames < App
  include LodoliteGemHost

  GAME_NAMES = ['Chess', 'Checkers', 'Color Cube', 'Theseus', 'Rock Paper Scissors',
                'Tic-Tac-Toe', 'Byte-Y-Mice'].freeze
  GAME_BLURBS = ['Full rules vs the computer', 'English Draughts with captures',
                 '3×3×3 cube turns and scrambles', 'Shannon’s maze-solving mouse',
                 'Deterministic seeded match', 'Best-of-three local match',
                 'Tick-driven maze chase'].freeze
  LINK_LABELS = LodoliteInfoPanel::LINK_LABELS
  LINK_URLS = LodoliteInfoPanel::LINK_URLS
  PACKAGE_NAMES = LodoliteInfoPanel::PACKAGE_NAMES

  MARGIN = 18
  GAP = 12
  LIST_GAP = 4
  CARD_MIN_H = 44
  CARD_MAX_H = 90
  LIST_ROW_H = 26
  HEADER_H = 132
  GEM_SIZE = 128
  TITLE_FADE = 25
  CARD_DELAY = 20
  CARD_STAGGER = 4
  CARD_FADE = 20
  FOOTER_DELAY = 20
  FOOTER_FADE = 20
  INTRO_TICKS = 64
  COMPACT_HEADER_H = 34
  FOOTER_H = 28
  FOCUS_GAMES = 0
  FOCUS_INFO = 1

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
    @focus_target = FOCUS_GAMES
    @info = LodoliteInfoPanel.new(self)
    @gem_intro = LodoliteGemIntro.new
    @intro = IntroFade.new
  end

  def hovered_index = @hover
  def copied? = @info.copied?
  def info_open? = @info.open?
  def info_hot? = @info.hot?
  def copy_hot? = @info.copy_hot?
  def info_pressed? = @info.pressed?
  def copy_pressed? = @info.copy_pressed?
  def info_focused? = @focus_target == FOCUS_INFO && !@info.open?
  def panel_scroll = @info.scroll
  def link_rects = @info.link_rects
  def link_hot? = @info.link_hot?
  def focused_link = @info.focus
  def link_status = @info.status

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

  def info_button_rect = @info.info_button_rect
  def info_button_at?(x, y) = @info.info_button_at?(x, y)
  def panel_rect = @info.panel_rect
  def copy_button_rect = @info.copy_rect

  # ---- attribution ----

  def badge_label(index) = (index + 1).to_s
  def info_lines = @info.info_lines
  def attribution_text = @info.attribution_text
  def copy_links = @info.copy_links

  def footer_text
    return 'Copied links' if copied?

    @info.footer_text(@last_opened)
  end

  # ---- actions ----

  def open_info
    hover(-1)
    @info.open
  end

  def close_info
    @info.close
    @focus_target = FOCUS_GAMES
  end

  def launch_game(index)
    return if index < 0 || index >= GAME_NAMES.size

    name = GAME_NAMES[index]
    RubyOS.launch(name)
    @last_opened = name
    @info.clear_copied
    invalidate
  end

  def move_focus(across, down)
    focus_games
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

  def focus_games
    return if @focus_target == FOCUS_GAMES

    @focus_target = FOCUS_GAMES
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
    when 'wheel' then wheel_pointer(event.wheel)
    when 'down' then press_pointer(event.x, event.y)
    when 'up' then @info.clear_pressed
    end
  end

  def wheel_pointer(delta)
    @info.open? ? @info.scroll_by(delta) : scroll_by(delta)
  end

  def move_pointer(x, y)
    if x < 0 || y < 0
      leave_pointer
      return
    end
    hover(@info.open? ? -1 : item_at(x, y))
    @info.update_pointer_hot(x, y)
  end

  def leave_pointer
    hover(-1)
    @info.leave
  end

  def press_pointer(x, y)
    if @info.info_button_at?(x, y)
      press_info_button
    elsif @info.open?
      press_panel(x, y)
    else
      press(item_at(x, y))
    end
  end

  def press_info_button
    return close_info if @info.open?

    hover(-1)
    @info.press_info
  end

  def press_panel(x, y)
    close_info if @info.press_panel?(x, y)
  end

  def hover(index)
    return if index == @hover

    @hover = index
    invalidate
  end

  def press(index)
    return if index < 0

    focus_games
    @focus = index
    launch_game(index)
  end

  def key(event)
    if @info.open?
      panel_key(event)
    else
      main_key(event)
    end
  end

  def main_key(event)
    case event.name
    when 'left' then move_focus(-1, 0)
    when 'right' then move_focus(1, 0)
    when 'up' then move_focus(0, -1)
    when 'down' then move_focus(0, 1)
    when 'enter', 'space' then @focus_target == FOCUS_INFO ? open_info : launch_game(@focus)
    when 'home' then jump_to(0)
    when 'end' then jump_to(GAME_NAMES.size - 1)
    when 'tab' then toggle_info_focus
    when 'i' then open_info
    when 'c' then copy_links
    when 'escape' then focus_games
    else number_key(event.char)
    end
  end

  def panel_key(event)
    case event.name
    when 'escape', 'i' then close_info
    else @info.handle_key(event)
    end
  end

  def toggle_info_focus
    @focus_target = @focus_target == FOCUS_INFO ? FOCUS_GAMES : FOCUS_INFO
    invalidate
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

  def game_focused?(index)
    @focus_target == FOCUS_GAMES && index == @focus
  end

  def draw_grid(canvas)
    index = 0
    while index < GAME_NAMES.size
      draw_card(canvas, index)
      cover_card(canvas, index)
      index += 1
    end
  end

  def draw_card(canvas, index)
    x, y, w, h = rect_for(index)
    focused = game_focused?(index)
    lit = @hover == index || focused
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
    UI.focus_ring(canvas, x - 2, top - 2, w + 4, h + 4, 12) if focused
  end

  def card_lift(index)
    return 2 if index == @hover
    return 1 if game_focused?(index)

    0
  end

  def card_color(index)
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.09) if index == @hover
    color = Gfx.mix(color, Theme.accent, 0.08) if game_focused?(index) && index != @hover
    color
  end

  def card_border(index, lit)
    border = Theme::BORDER
    border = Gfx.mix(border, Theme::TEXT, index == @hover ? 0.38 : 0.22) if lit
    border = Gfx.mix(border, Theme::TEXT, 0.28) if game_focused?(index) && index != @hover
    border = Gfx.mix(border, Theme.accent, 0.45) if game_focused?(index)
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
      cover_card(canvas, index)
      index += 1
    end
    canvas.noclip
    UI.scrollbar(canvas, margin + content_w - 8, content_top, 8, content_h, @scroll, visible_rows,
                 GAME_NAMES.size)
  end

  def draw_row(canvas, index)
    x, y, w, h = rect_for(index)
    focused = game_focused?(index)
    lit = @hover == index || focused
    color = Theme::PANEL
    color = Gfx.mix(color, 0xFFFFFFFF, 0.09) if index == @hover
    color = Gfx.mix(color, Theme.accent, 0.08) if focused && index != @hover
    canvas.rrect(x, y, w, h, 7, color)
    canvas.rrect_line(x, y, w, h, 7, card_border(index, lit))
    draw_edge(canvas, x + 1, y + 4, 2, h - 8, 1, index == @hover ? Theme::ACCENT2 : Theme.accent) if lit
    draw_game_icon(canvas, index, x + 6, y + 3, 20)
    draw_badge(canvas, index, x + w - 16, y + (h / 2), 8, lit)
    UI.text_fit(canvas, x + 32, y + 5, GAME_NAMES[index], w - 58, Theme::TEXT, Gfx::SMALL)
    UI.focus_ring(canvas, x - 1, y - 1, w + 2, h + 2, 8) if focused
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
end
