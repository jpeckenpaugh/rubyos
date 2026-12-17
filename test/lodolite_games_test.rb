# Tests of the Lodolite Games launcher on the host's Ruby:
#   ruby test/lodolite_games_test.rb
require 'minitest/autorun'

class App
  attr_accessor :window

  def initialize = nil
  def invalidate = nil
  def width = 640
  def height = 470
end

module UI
  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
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
    @games.mouse(Event.new('leave', '', 'leave', 0, 0, nil))
    @games.mouse(Event.new('move', '', 'move', -1, -1, nil))
    key('1', '1')
    assert_equal ['Chess'], RubyOS.launched
  end
end
