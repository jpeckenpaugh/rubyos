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
  def clip(x, y, w, h) = record(:clip, x, y, w, h)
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
    attr_accessor :launched
  end

  def self.launch(name) = launched << name
  def self.sample(_name) = nil
end

require_relative '../apps/lodolite_games'

class LodoliteGamesTest < Minitest::Test
  Event = Struct.new(:name, :char, :kind, :x, :y, :wheel)

  def setup
    RubyOS.launched = []
    Clipboard.text = +''
    @games = LodoliteGames.new
  end

  def key(name, char = '')
    @games.key(Event.new(name, char, nil, nil, nil, nil))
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
    @games.mouse(Event.new('down', '', 'down', 50, 90, nil))
    assert_equal ['Chess'], RubyOS.launched
    key('enter')
    assert_equal %w[Chess Chess], RubyOS.launched
  end

  def test_hover_and_leave_clear_state
    @games.mouse(Event.new('move', '', 'move', 50, 90, nil))
    assert_equal 0, @games.hovered_index
    @games.mouse(Event.new('leave', '', 'leave', 0, 0, nil))
    assert_equal(-1, @games.hovered_index)
    @games.mouse(Event.new('move', '', 'move', 50, 90, nil))
    @games.mouse(Event.new('move', '', 'move', -1, -1, nil))
    assert_equal(-1, @games.hovered_index)
    key('1', '1')
    assert_equal ['Chess'], RubyOS.launched
  end

  def test_badge_labels_number_the_cards_one_to_seven
    labels = (0...7).map { |index| @games.badge_label(index) }
    assert_equal %w[1 2 3 4 5 6 7], labels
  end

  def test_attribution_text_names_upstream_and_all_crates
    text = @games.attribution_text
    assert_includes text, 'github.com/jpeckenpaugh/ldlt-games'
    LodoliteGames::PACKAGE_NAMES.each { |name| assert_includes text, name }
    assert_equal 7, LodoliteGames::PACKAGE_NAMES.size
  end

  def test_c_shortcut_copies_attribution_links_and_confirms
    key('c')
    assert_equal @games.attribution_text, Clipboard.text
    assert @games.copied?
    assert_equal 'Copied links', @games.footer_text
  end

  def test_copy_links_footer_button_click
    bx, by, bw, bh = @games.copy_button_rect
    @games.mouse(Event.new('down', '', 'down', bx + (bw / 2), by + (bh / 2), nil))
    assert_equal @games.attribution_text, Clipboard.text
    assert_equal 'Copied links', @games.footer_text
    assert_empty RubyOS.launched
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

  def test_full_draw_shows_upstream_and_all_crates
    canvas = FakeCanvas.new
    @games.draw(canvas)
    joined = canvas.strings.join("\n")
    assert_includes joined, 'github.com/jpeckenpaugh/ldlt-games'
    LodoliteGames::PACKAGE_NAMES.each { |name| assert_includes joined, name }
    assert(canvas.calls.any? { |name, args| name == :button && args[4] == 'Copy links' })
    assert(canvas.calls.any? { |name, args| name == :text_center && args[4].to_s.match?(/[1-7]/) })
  end

  def test_compact_layout_fits_200_by_120_and_hides_attribution_detail
    @games.width = 200
    @games.height = 120
    assert @games.compact?
    assert_equal 1, @games.columns
    canvas = FakeCanvas.new
    @games.draw(canvas)
    joined = canvas.strings.join("\n")
    refute_includes joined, 'github.com/jpeckenpaugh/ldlt-games'
    refute(canvas.calls.any? { |name, _args| name == :button })
    assert(canvas.calls.any? { |name, _args| name == :text_center })
    key('c')
    assert_equal @games.attribution_text, Clipboard.text
  end

  private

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
