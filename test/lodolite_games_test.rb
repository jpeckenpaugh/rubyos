# Tests of the Lodolite Games launcher on the host's Ruby:
#   ruby test/lodolite_games_test.rb
require 'minitest/autorun'
require_relative '../lib/clipboard'

class App
  attr_accessor :window, :width, :height

  def initialize
    @width = 640
    @height = 470
  end

  def invalidate = nil
end

module UI
  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end

  def self.text_fit(canvas, x, y, text, _room, color, font = Gfx::UI)
    canvas.text(x, y, text, color, font)
  end

  def self.wrap_to(canvas, text, room, font = Gfx::UI)
    lines = []
    line = +''
    text.split.each do |word|
      longer = line.empty? ? word : "#{line} #{word}"
      if canvas.text_w(longer, font) > room && !line.empty?
        lines << line
        line = word
      else
        line = longer
      end
    end
    lines << line unless line.empty?
    lines
  end

  def self.focus_ring(canvas, x, y, w, h, radius)
    canvas.rrect_line(x - 2, y - 2, w + 4, h + 4, radius + 2, Theme::BLUE)
  end

  def self.scrollbar(canvas, x, y, w, h, first, shown, total)
    return if total <= shown

    canvas.rrect(x, y, w, h, 2, Theme::FAINT) if first >= 0
  end
end

module Gfx
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4

  def self.mix(from, to, amount)
    weight = (amount * 256).round
    keep = 256 - weight
    red_blue = ((((from & 0xFF00FF) * keep) + ((to & 0xFF00FF) * weight)) >> 8) & 0xFF00FF
    green = ((((from >> 8) & 0xFF00FF) * keep) + (((to >> 8) & 0xFF00FF) * weight)) & 0xFF00FF00
    red_blue | green
  end
end

module Theme
  WINDOW = 0xFF1C1D26
  PANEL = 0xFF252733
  FIELD = 0xFF14151C
  BORDER = 0xFF343747
  TEXT = 0xFFE8E9F0
  DIM = 0xFF9095A8
  FAINT = 0xFF5A5F73
  ACCENT = 0xFFE5245E
  ACCENT2 = 0xFF7C5CFF
  BLUE = 0xFF4C9AFF
  GREEN = 0xFF3DD68C
  TITLE_OFF = 0xFF20212B

  def self.accent = ACCENT
end

class FakeCanvas
  attr_reader :calls

  def initialize
    @calls = []
  end

  def clear(color) = record(:clear, color)
  def text(x, y, str, color, font) = record(:text, x, y, str, color, font)
  def text_w(str, _font) = str.length * 6
  def rrect(x, y, w, h, radius, color) = record(:rrect, x, y, w, h, radius, color)
  def rrect_line(x, y, w, h, radius, color) = record(:rrect_line, x, y, w, h, radius, color)
  def circle(cx, cy, radius, color) = record(:circle, cx, cy, radius, color)
  def tri(x0, y0, x1, y1, x2, y2, color) = record(:tri, x0, y0, x1, y1, x2, y2, color)
  def line(x0, y0, x1, y1, color) = record(:line, x0, y0, x1, y1, color)
  def fill(x, y, w, h, color) = record(:fill, x, y, w, h, color)
  def shadow(x, y, w, h, radius, size, alpha) = record(:shadow, x, y, w, h, radius, size, alpha)
  def clip(x, y, w, h) = record(:clip, x, y, w, h)
  def scale(src, x, y, w, h) = record(:scale, src, x, y, w, h)
  def noclip = record(:noclip)

  def text_center(x, y, w, h, str, color, font)
    record(:text_center, x, y, w, h, str, color, font)
  end

  def button(x, y, w, h, label, hot: false, primary: false)
    record(:button, x, y, w, h, label, hot, primary)
  end

  def strings
    @calls.filter_map { |name, args| args[2] if name == :text }
  end

  private

  def record(name, *args)
    @calls << [name, args]
  end
end

module RubyOS
  class << self
    attr_accessor :launched, :opened_urls
  end

  def self.launch(name) = launched << name
  def self.sample(_name) = nil

  def self.open_url(url)
    opened_urls << url
    'Opening in a new tab…'
  end
end

module Port
  class << self
    attr_accessor :ticks
  end

  self.ticks = 0
end

class Canvas
  attr_reader :w, :h, :px

  def initialize(w, h, color = 0)
    @w = w
    @h = h
    @px = Array.new(w * h, color)
  end
end

require_relative '../apps/lodolite_games'

class LodoliteGamesTest < Minitest::Test
  Event = Struct.new(:name, :char, :kind, :x, :y, :wheel, :shift)

  def setup
    Port.ticks = 0
    RubyOS.launched = []
    RubyOS.opened_urls = []
    Clipboard.text = +''
    @games = LodoliteGames.new
  end

  def key(name, char = '')
    @games.key(Event.new(name, char, nil, nil, nil, nil, false))
  end

  def test_game_list_has_the_seven_lodolite_games
    assert_equal ['Chess', 'Checkers', 'Color Cube', 'Theseus', 'Rock Paper Scissors',
                  'Tic-Tac-Toe', 'Byte-Y-Mice'], LodoliteGames::GAME_NAMES
    assert_equal LodoliteGames::GAME_NAMES.size, LodoliteGames::GAME_BLURBS.size
  end

  def test_number_keys_and_enter_launch_games
    key('2', '2')
    assert_equal ['Checkers'], RubyOS.launched
    key('enter')
    assert_equal %w[Checkers Checkers], RubyOS.launched
  end

  def test_arrows_move_focus_and_enter_launches_it
    key('right')
    key('down')
    key('left')
    key('enter')
    assert_equal ['Color Cube'], RubyOS.launched
  end

  def test_mouse_click_on_card_launches_and_sets_focus
    x, y, w, h = @games.rect_for(0)
    @games.mouse(Event.new('down', '', 'down', x + (w / 2), y + (h / 2), nil))
    assert_equal ['Chess'], RubyOS.launched
    key('enter')
    assert_equal %w[Chess Chess], RubyOS.launched
  end

  def test_hover_and_leave_clear_state
    x, y, w, h = @games.rect_for(0)
    @games.mouse(Event.new('move', '', 'move', x + (w / 2), y + (h / 2), nil))
    assert_equal 0, @games.hovered_index
    @games.mouse(Event.new('leave', '', 'leave', 0, 0, nil))
    assert_equal(-1, @games.hovered_index)
    @games.mouse(Event.new('move', '', 'move', x + (w / 2), y + (h / 2), nil))
    @games.mouse(Event.new('move', '', 'move', -1, -1, nil))
    assert_equal(-1, @games.hovered_index)
    key('1', '1')
    assert_equal ['Chess'], RubyOS.launched
  end

  def test_badge_labels_number_the_cards_one_to_seven
    labels = (0...7).map { |index| @games.badge_label(index) }
    assert_equal %w[1 2 3 4 5 6 7], labels
  end

  def test_attribution_text_names_all_links_crates_and_licenses
    assert_equal ['https://lodolite.net/',
                  'https://github.com/jpeckenpaugh/',
                  'https://crates.io/users/jpeckenpaugh'], LodoliteGames::LINK_URLS
    assert_equal 3, LodoliteGames::LINK_LABELS.size
    text = @games.attribution_text
    LodoliteGames::LINK_URLS.each { |url| assert_includes text, url }
    LodoliteGames::PACKAGE_NAMES.each { |name| assert_includes text, name }
    assert_equal 7, LodoliteGames::PACKAGE_NAMES.size
    assert_includes text, 'MIT'
    assert_includes text, 'Apache-2.0'
    assert_includes text, 'ldlt-games'
    refute_includes text, 'github.com/jpeckenpaugh/ldlt-games'
  end

  def test_c_shortcut_copies_attribution_links_and_confirms
    key('c')
    assert_equal @games.attribution_text, Clipboard.text
    assert @games.copied?
    assert_equal 'Copied links', @games.footer_text
  end

  def test_main_view_hides_attribution_and_offers_info_instead_of_copy_links
    canvas = FakeCanvas.new
    @games.draw(canvas)
    joined = canvas.strings.join("\n")
    refute_includes joined, 'github.com/jpeckenpaugh/ldlt-games'
    LodoliteGames::LINK_URLS.each { |url| refute_includes joined, url }
    refute_includes joined, 'ldlt-games'
    LodoliteGames::PACKAGE_NAMES.each { |name| refute_includes joined, name }
    refute_includes joined, 'Crates'
    refute_includes joined, 'C copies links'
    refute_includes joined, 'Copy links'
    assert_includes joined, 'I info'
    assert(texts(canvas).include?('Info'))
    assert(canvas.calls.any? { |name, args| name == :text_center && args[4].to_s.match?(/[1-7]/) })
  end

  def test_info_button_click_opens_panel_without_launching_a_game
    click_center(@games.info_button_rect)
    assert @games.info_open?
    assert_empty RubyOS.launched
    canvas = FakeCanvas.new
    @games.draw(canvas)
    joined = texts(canvas).join("\n")
    assert_includes joined, 'About Lodolite Games'
    LodoliteGames::LINK_URLS.each { |url| assert_includes joined, url }
    assert_includes joined, 'Lodolite website'
    assert_includes joined, 'GitHub profile'
    assert_includes joined, 'Crates.io packages'
    assert_includes joined, 'Crates.io packages:'
    LodoliteGames::PACKAGE_NAMES.each { |name| assert_includes joined, name }
    assert_includes joined, 'MIT'
    assert_includes joined, 'Apache-2.0'
    assert_includes joined, 'Copy links'
  end

  def test_i_shortcut_toggles_info_and_escape_closes_it
    key('i')
    assert @games.info_open?
    assert_empty RubyOS.launched
    key('i')
    refute @games.info_open?
    key('i')
    assert @games.info_open?
    key('escape')
    refute @games.info_open?
    assert_empty RubyOS.launched
  end

  def test_clicking_info_button_again_closes_panel
    click_center(@games.info_button_rect)
    assert @games.info_open?
    click_center(@games.info_button_rect)
    refute @games.info_open?
    assert_empty RubyOS.launched
  end

  def test_clicking_inside_panel_keeps_it_open_and_outside_closes_without_launch
    key('i')
    px, py, = @games.panel_rect
    @games.mouse(Event.new('down', '', 'down', px + 4, py + 4, nil))
    assert @games.info_open?
    @games.mouse(Event.new('down', '', 'down', 20, 90, nil))
    refute @games.info_open?
    assert_empty RubyOS.launched
  end

  def test_overlay_blocks_game_keys_and_clicks_while_info_is_open
    key('i')
    key('1', '1')
    key('enter')
    key('down')
    @games.mouse(Event.new('down', '', 'down', 20, 90, nil))
    assert_empty RubyOS.launched
    refute @games.info_open?
  end

  def test_copy_links_button_and_c_inside_panel_confirm_copied_links
    key('i')
    click_center(@games.copy_button_rect)
    assert_equal @games.attribution_text, Clipboard.text
    assert @games.copied?
    assert_empty RubyOS.launched
    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert_includes texts(canvas), 'Copied links'

    Clipboard.text = +''
    key('c')
    assert_equal @games.attribution_text, Clipboard.text
    assert @games.copied?
  end

  def test_info_and_copy_buttons_have_hover_pressed_and_keyboard_focus_states
    key('tab')
    assert @games.info_focused?
    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert_focus_ring_at(canvas, @games.info_button_rect)

    ix, iy, iw, ih = @games.info_button_rect
    @games.mouse(Event.new('move', '', 'move', ix + (iw / 2), iy + (ih / 2), nil))
    assert @games.info_hot?
    @games.mouse(Event.new('down', '', 'down', ix + (iw / 2), iy + (ih / 2), nil))
    assert @games.info_open?
    assert @games.info_pressed?
    @games.mouse(Event.new('move', '', 'leave', 0, 0, nil))
    refute @games.info_hot?
    refute @games.info_pressed?

    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert_focus_ring_at(canvas, @games.copy_button_rect)

    cx, cy, cw, ch = @games.copy_button_rect
    @games.mouse(Event.new('move', '', 'move', cx + (cw / 2), cy + (ch / 2), nil))
    assert @games.copy_hot?
    @games.mouse(Event.new('down', '', 'down', cx + (cw / 2), cy + (ch / 2), nil))
    assert @games.copy_pressed?
    assert @games.copied?
    @games.mouse(Event.new('up', '', 'up', cx + (cw / 2), cy + (ch / 2), nil))
    refute @games.copy_pressed?
  end

  def test_tab_and_enter_activate_info_and_escape_returns_to_games
    key('tab')
    assert @games.info_focused?
    key('enter')
    assert @games.info_open?
    key('escape')
    refute @games.info_focused?
    key('right')
    key('enter')
    assert_equal ['Checkers'], RubyOS.launched
  end

  def test_icons_draw_all_games_within_their_tile_and_ignore_bad_indexes
    7.times do |index|
      [42, 20].each do |size|
        canvas = FakeCanvas.new
        @games.draw_game_icon(canvas, index, 10, 20, size)
        refute_empty canvas.calls
        assert_equal [:rrect, [10, 20, size, size, [size / 5, 3].max]],
                     [canvas.calls.first[0], canvas.calls.first[1][0, 5]]
        assert_icon_within(canvas, 10, 20, size)
      end
    end
    canvas = FakeCanvas.new
    @games.draw_game_icon(canvas, -1, 10, 20, 42)
    @games.draw_game_icon(canvas, 7, 10, 20, 42)
    assert_empty canvas.calls
  end

  def test_compact_layout_fits_200_by_120_and_shows_info_button
    @games.width = 200
    @games.height = 120
    assert @games.compact?
    assert_equal 1, @games.columns
    canvas = FakeCanvas.new
    @games.draw(canvas)
    joined = texts(canvas).join("\n")
    refute_includes joined, 'github.com/jpeckenpaugh/ldlt-games'
    LodoliteGames::LINK_URLS.each { |url| refute_includes joined, url }
    LodoliteGames::PACKAGE_NAMES.each { |name| refute_includes joined, name }
    assert_includes texts(canvas), 'Info'
    assert(canvas.calls.any? { |name, _args| name == :text_center })

    click_center(@games.info_button_rect)
    assert @games.info_open?
    assert_empty RubyOS.launched
    px, py, pw, ph = @games.panel_rect
    assert_operator px, :>=, 0
    assert_operator py, :>=, 0
    assert_operator px + pw, :<=, 200
    assert_operator py + ph, :<=, 120
    panel_canvas = FakeCanvas.new
    @games.draw(panel_canvas)
    assert_includes texts(panel_canvas).join("\n"), 'About Lodolite Games'
  end

  def test_compact_info_panel_scrolls_and_copies_links
    @games.width = 200
    @games.height = 120
    key('i')
    @games.draw(FakeCanvas.new)
    assert_equal 0, @games.panel_scroll

    4.times { key('down') }
    assert_operator @games.panel_scroll, :>, 0
    scrolled = FakeCanvas.new
    @games.draw(scrolled)
    assert_includes texts(scrolled).join("\n"), 'Lodolite website'
    key('home')
    assert_equal 0, @games.panel_scroll
    key('end')
    assert_operator @games.panel_scroll, :>, 0

    click_center(@games.copy_button_rect)
    assert_equal @games.attribution_text, Clipboard.text
    assert @games.copied?
    assert_empty RubyOS.launched
    key('escape')
    refute @games.info_open?
    key('c')
    assert_equal @games.attribution_text, Clipboard.text
  end

  def test_link_rows_click_open_each_url_without_closing_panel
    key('i')
    @games.draw(FakeCanvas.new)
    rects = @games.link_rects
    assert_equal 3, rects.size
    rects.each_with_index do |rect, index|
      click_center(rect)
      assert_equal LodoliteGames::LINK_URLS[index], RubyOS.opened_urls.last
      assert @games.info_open?
      assert_equal index, @games.focused_link
      assert_equal 'Opening in a new tab…', @games.link_status
    end
    assert_equal LodoliteGames::LINK_URLS, RubyOS.opened_urls
    assert_empty RubyOS.launched
  end

  def test_keyboard_chooses_and_opens_links_with_enter_space_and_numbers
    key('i')
    @games.draw(FakeCanvas.new)
    assert_equal 0, @games.focused_link
    key('right')
    assert_equal 1, @games.focused_link
    key('enter')
    assert_equal [LodoliteGames::LINK_URLS[1]], RubyOS.opened_urls
    key('left')
    key('space')
    assert_equal [LodoliteGames::LINK_URLS[1], LodoliteGames::LINK_URLS[0]], RubyOS.opened_urls
    key('3', '3')
    assert_equal LodoliteGames::LINK_URLS[2], RubyOS.opened_urls.last
    assert_equal 3, RubyOS.opened_urls.size
    assert_empty RubyOS.launched
  end

  def test_link_hover_and_keyboard_focus_are_drawn
    key('i')
    @games.draw(FakeCanvas.new)
    rect = @games.link_rects[1]
    @games.mouse(Event.new('move', '', 'move', rect[0] + 4, rect[1] + 4, nil))
    assert_equal 1, @games.link_hot?
    @games.mouse(Event.new('leave', '', 'leave', 0, 0, nil))
    assert_equal(-1, @games.link_hot?)

    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert_focus_ring_at(canvas, @games.link_rects[0])
    key('right')
    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert_focus_ring_at(canvas, @games.link_rects[1])
  end

  def test_gem_intro_draws_in_header_and_finishes
    assert_equal [256, 256], [LodoliteGem.image.w, LodoliteGem.image.h]
    canvas = FakeCanvas.new
    @games.draw(canvas)
    assert(canvas.calls.any? { |name, _args| name == :scale })
    intro = @games.instance_variable_get(:@gem_intro)
    assert intro.active?
    Port.ticks = 25
    @games.tick
    assert intro.active?
    Port.ticks = 50
    @games.tick
    refute intro.active?
    final = FakeCanvas.new
    @games.draw(final)
    scale = final.calls.find { |name, _args| name == :scale }
    assert_equal [LodoliteGames::GEM_SIZE, LodoliteGames::GEM_SIZE], scale[1][3, 2]
  end

  private

  def click_center(rect)
    x, y, w, h = rect
    @games.mouse(Event.new('down', '', 'down', x + (w / 2), y + (h / 2), nil))
  end

  def texts(canvas)
    canvas.calls.filter_map do |name, args|
      case name
      when :text then args[2]
      when :text_center then args[4]
      end
    end
  end

  def assert_focus_ring_at(canvas, rect)
    x, y, w, h = rect
    assert(canvas.calls.any? do |name, args|
      name == :rrect_line && args[0] == x - 2 && args[1] == y - 2 &&
        args[2] == w + 4 && args[3] == h + 4 && args[5] == Theme::BLUE
    end, "expected a focus ring around #{rect.inspect}")
  end

  def assert_icon_within(canvas, x, y, size)
    canvas.calls.drop(1).each do |name, args|
      min_x, max_x, min_y, max_y = primitive_bounds(name, args)
      assert_operator min_x, :>=, x, "#{name} left edge outside icon"
      assert_operator max_x, :<=, x + size, "#{name} right edge outside icon"
      assert_operator min_y, :>=, y, "#{name} top edge outside icon"
      assert_operator max_y, :<=, y + size, "#{name} bottom edge outside icon"
    end
  end

  def primitive_bounds(name, args)
    case name
    when :rrect, :fill
      [args[0], args[0] + args[2], args[1], args[1] + args[3]]
    when :circle
      [args[0] - args[2], args[0] + args[2], args[1] - args[2], args[1] + args[2]]
    when :tri
      [args[0, 6].values_at(0, 2, 4).min, args[0, 6].values_at(0, 2, 4).max,
       args[0, 6].values_at(1, 3, 5).min, args[0, 6].values_at(1, 3, 5).max]
    when :line
      [args[0, 4].values_at(0, 2).min, args[0, 4].values_at(0, 2).max,
       args[0, 4].values_at(1, 3).min, args[0, 4].values_at(1, 3).max]
    else
      [0, 0, 0, 0]
    end
  end
end
