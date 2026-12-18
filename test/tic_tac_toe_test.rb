# Tests of Tic-Tac-Toe (apps/tic_tac_toe.rb) on the host's Ruby:
#   ruby test/tic_tac_toe_test.rb
# The rule tests mirror ldlt-ttt 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

class App
  attr_accessor :window

  def initialize = nil
  def invalidate = nil
  def width = @window ? @window.cw : 480
  def height = @window ? @window.ch : 560
end

module Theme
  WINDOW = 0xFF1C1D26
  PANEL = 0xFF252733
  FIELD = 0xFF14151C
  BORDER = 0xFF343747
  TEXT = 0xFFE8E9F0
  DIM = 0xFF9095A8
  FAINT = 0xFF5A5F73
  YELLOW = 0xFFFFC145
  GREEN = 0xFF3DD68C
  BLUE = 0xFF4C9AFF

  def self.accent = 0xFFE5245E
end

module Gfx
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4
  HUGE = 5

  def self.mix(from, _to, _amount) = from
  def self.alpha(color, alpha) = (color & 0xFFFFFF) | (alpha << 24)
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

  def self.disabled_button(canvas, x, y, w, h, label)
    canvas.rrect_line(x, y, w, h, 7, Theme::BORDER)
    canvas.text_center(x, y, w, h, label, Theme::FAINT, Gfx::UI)
  end
end

class FakeCanvas
  attr_reader :calls

  def initialize
    @calls = []
  end

  def clear(color) = @calls << [:clear, color]
  def fill(x, y, w, h, color) = @calls << [:fill, x, y, w, h, color]
  def rrect(x, y, w, h, r, color) = @calls << [:rrect, x, y, w, h, r, color]
  def rrect_line(x, y, w, h, r, color) = @calls << [:rrect_line, x, y, w, h, r, color]
  def circle(cx, cy, r, color) = @calls << [:circle, cx, cy, r, color]
  def line(x0, y0, x1, y1, color) = @calls << [:line, x0, y0, x1, y1, color]

  def text(x, y, str, color, font = Gfx::UI, room = nil)
    @calls << [:text, x, y, str, color, font, room]
    x + text_w(str, font)
  end

  def text_w(str, _font) = str.length * 7

  def text_center(x, y, w, h, str, color, font = Gfx::UI)
    @calls << [:text_center, x, y, w, h, str, color, font]
  end

  def scale(src, x, y, w, h) = @calls << [:scale, src, x, y, w, h]

  def button(x, y, w, h, label, hot: false, primary: false)
    @calls << [:button, x, y, w, h, label, hot, primary]
  end
end

module Port
  @ticks = 0

  def self.ticks = @ticks

  def self.ticks=(value)
    @ticks = value
  end
end

class Canvas
  attr_reader :w, :h, :px

  def initialize(w, h, color = 0)
    @w = w
    @h = h
    @px = Array.new(w * h, color)
  end
end

require_relative '../apps/tic_tac_toe'

class TicTacToeTest < Minitest::Test
  R = TicTacToeRound
  G = TicTacToeGame
  KeyStub = Struct.new(:name, :char)

  def setup
    @game = G.new(3)
  end

  def started_ttt(players = 2)
    app = TicTacToe.new
    app.start_game(players)
    app
  end

  # ---- helpers, matching the Rust tests ----

  def x_round(game)
    moves = game.round.turn == R::X ? [0, 3, 1, 4, 2] : [3, 0, 4, 1, 8, 2]
    moves.each { |square| assert_nil game.place(square) }
  end

  def o_round(game)
    moves = game.round.turn == R::X ? [0, 4, 1, 2, 8, 6] : [4, 0, 2, 1, 6]
    moves.each { |square| assert_nil game.place(square) }
  end

  def draw_round(game)
    [0, 1, 2, 4, 3, 5, 7, 6, 8].each { |square| assert_nil game.place(square) }
  end

  def play_round(round, moves)
    round = Marshal.load(Marshal.dump(round))
    moves.each { |square| assert_nil round.place(square) }
    round
  end

  def round_snapshot(round)
    [round.board.dup, round.turn, round.status, round.ply, round.winning_line&.dup]
  end

  def game_snapshot(game)
    [game.rounds, round_snapshot(game.round), game.results.dup, game.status]
  end

  # ---- round ----

  def test_new_round_is_x_turn_and_empty
    round = R.new
    assert_equal R::IN_PROGRESS, round.status
    assert_equal R::X, round.turn
    assert_equal 0, round.ply
    assert_nil round.winning_line
    assert_equal 0b1_1111_1111, round.legal_mask
    assert_equal (0..8).to_a, round.legal_squares
    9.times { |square| assert_equal R::EMPTY, round.cell(square) }
    assert_nil round.cell(9)
    assert_nil round.cell(-1)
  end

  def test_new_round_can_start_with_o
    round = R.new(R::O)
    assert_equal R::O, round.turn
    assert_nil round.place(4)
    assert_equal R::O, round.cell(4)
    assert_equal R::X, round.turn
  end

  def test_turns_alternate_and_marks_are_placed
    round = R.new
    assert_nil round.place(4)
    assert_equal R::X, round.cell(4)
    assert_equal R::O, round.turn
    assert_nil round.place(0)
    assert_equal R::O, round.cell(0)
    assert_equal R::X, round.turn
    assert_equal 2, round.ply
  end

  def test_occupied_move_is_rejected_without_mutation
    round = play_round(R.new, [4])
    before = round_snapshot(round)
    assert_equal R::OCCUPIED, round.place(4)
    assert_equal before, round_snapshot(round)
  end

  def test_out_of_range_is_rejected_without_mutation
    round = R.new
    before = round_snapshot(round)
    assert_equal R::OUT_OF_RANGE, round.place(9)
    assert_equal before, round_snapshot(round)
    assert_equal R::OUT_OF_RANGE, round.place(-1)
    assert_equal before, round_snapshot(round)
  end

  def test_x_wins_top_row
    round = play_round(R.new, [0, 3, 1, 4, 2])
    assert_equal R::X_WINS, round.status
    assert_equal [0, 1, 2], round.winning_line
    assert_equal 5, round.ply
    assert_equal R::X, round.turn # still the last mover after a win
    assert_equal 'x_wins', round.status_name
  end

  def test_o_wins_diagonal
    round = play_round(R.new, [0, 4, 1, 2, 8, 6])
    assert_equal R::O_WINS, round.status
    assert_equal [2, 4, 6], round.winning_line
    assert_equal R::O, round.turn
  end

  def test_full_board_without_line_is_a_draw
    round = play_round(R.new, [0, 1, 2, 4, 3, 5, 7, 6, 8])
    assert_equal R::DRAW, round.status
    assert_nil round.winning_line
    assert_equal 9, round.ply
    assert_equal R::X, round.turn # still the last mover after a draw
    assert_equal 'draw', round.status_name
  end

  def test_winning_line_uses_the_reference_order
    # X completes both 3-4-5 and 1-4-7 with the last move at 4.
    round = play_round(R.new, [1, 0, 7, 2, 3, 6, 5, 8, 4])
    assert_equal R::X_WINS, round.status
    assert_equal [3, 4, 5], round.winning_line
  end

  def test_finished_round_rejects_place_until_reset
    round = play_round(R.new, [0, 3, 1, 4, 2])
    before = round_snapshot(round)
    assert_equal R::ROUND_OVER, round.place(8)
    assert_equal before, round_snapshot(round)

    round.reset
    assert_equal round_snapshot(R.new), round_snapshot(round)
  end

  def test_reset_works_mid_round
    round = play_round(R.new, [4, 0])
    round.reset
    assert_equal R::IN_PROGRESS, round.status
    assert_equal 0, round.ply
    assert_equal R::X, round.turn
    assert_equal R::EMPTY, round.cell(4)
  end

  def test_legal_mask_tracks_occupied_squares
    round = play_round(R.new, [4, 0])
    assert_equal 0, round.legal_mask & (1 << 4)
    assert_equal 0, round.legal_mask & (1 << 0)
    refute_equal 0, round.legal_mask & (1 << 8)
    refute_includes round.legal_squares, 4
    refute round.legal?(4)
  end

  def test_exhaustive_single_round_states_match_the_reference
    seen = {}
    terminals = [0]
    walk_round(R.new(R::X), seen, terminals)
    assert_equal 5478, seen.size
    assert_equal 958, terminals[0]
  end

  # ---- match ----

  def test_validates_rounds
    [G::MIN_ROUNDS, 2, 3, 10].each { |rounds| assert_equal rounds, G.new(rounds).rounds }
    assert_raises(ArgumentError) { G.new(0) }
    assert_raises(ArgumentError) { G.new(11) }
  end

  def test_default_is_three_rounds
    assert_equal 3, @game.rounds
    assert_equal G::IN_PROGRESS, @game.status
    assert_equal [0, 0, 0], [@game.x_wins, @game.o_wins, @game.draws]
    assert_equal 0, @game.played
    assert_equal 1, @game.round_number
    assert_equal 2, @game.win_target
    assert_equal R::X, @game.round.turn
    assert_equal [0, 0, 3], [@game.completed_rounds, @game.x_wins, @game.remaining_rounds]
  end

  def test_opening_player_alternates_each_round
    assert_equal R::X, @game.round.turn
    x_round(@game)
    assert_nil @game.next_round
    assert_equal R::O, @game.round.turn

    draw_round(@game)
    assert_nil @game.next_round
    assert_equal R::X, @game.round.turn
  end

  def test_a_drawn_round_still_advances_the_opener
    draw_round(@game)
    assert_nil @game.next_round
    assert_equal R::O, @game.round.turn
  end

  def test_x_takes_two_rounds_and_clinches
    x_round(@game)
    assert_equal G::IN_PROGRESS, @game.status
    assert_equal [1, 0, 0], [@game.x_wins, @game.o_wins, @game.draws]

    assert_nil @game.next_round
    x_round(@game)

    assert_equal G::X_WINS, @game.status
    assert_equal [2, 0, 0], [@game.x_wins, @game.o_wins, @game.draws]
    assert_equal 2, @game.completed_rounds
    assert_equal [G::X_WINS, G::X_WINS, nil], @game.results
    assert_equal 2, @game.round_number
    assert_equal 0, @game.remaining_rounds
    assert_equal G::MATCH_OVER, @game.next_round
    assert_equal G::MATCH_OVER, @game.place(8)
  end

  def test_x_o_x_plays_all_three_rounds
    x_round(@game)
    assert_nil @game.next_round
    o_round(@game)
    assert_equal G::IN_PROGRESS, @game.status
    assert_nil @game.next_round
    x_round(@game)

    assert_equal G::X_WINS, @game.status
    assert_equal [2, 1, 0], [@game.x_wins, @game.o_wins, @game.draws]
    assert_equal 3, @game.completed_rounds
  end

  def test_x_o_draw_is_a_match_draw
    x_round(@game)
    assert_nil @game.next_round
    o_round(@game)
    assert_nil @game.next_round
    draw_round(@game)

    assert_equal G::DRAW, @game.status
    assert_equal [1, 1, 1], [@game.x_wins, @game.o_wins, @game.draws]
    assert_equal 3, @game.completed_rounds
  end

  def test_x_with_two_drawn_rounds_wins_by_majority
    x_round(@game)
    assert_nil @game.next_round
    draw_round(@game)
    assert_nil @game.next_round
    draw_round(@game)

    assert_equal G::X_WINS, @game.status
    assert_equal [1, 0, 2], [@game.x_wins, @game.o_wins, @game.draws]
    assert_equal 3, @game.completed_rounds
  end

  def test_three_draws_are_a_match_draw
    draw_round(@game)
    assert_nil @game.next_round
    draw_round(@game)
    assert_nil @game.next_round
    draw_round(@game)

    assert_equal G::DRAW, @game.status
    assert_equal [0, 0, 3], [@game.x_wins, @game.o_wins, @game.draws]
  end

  def test_next_round_requires_a_finished_round
    before = game_snapshot(@game)
    assert_equal G::ROUND_IN_PROGRESS, @game.next_round
    assert_equal before, game_snapshot(@game)
  end

  def test_place_after_round_requires_next_round
    x_round(@game)
    before = game_snapshot(@game)
    assert_equal G::ROUND_OVER, @game.place(8)
    assert_equal before, game_snapshot(@game)
  end

  def test_place_rejections_do_not_mutate_the_match
    before = game_snapshot(@game)
    assert_equal R::OUT_OF_RANGE, @game.place(9)
    assert_equal before, game_snapshot(@game)
    assert_nil @game.place(4)
    before = game_snapshot(@game)
    assert_equal R::OCCUPIED, @game.place(4)
    assert_equal before, game_snapshot(@game)
  end

  def test_reset_preserves_rounds
    game = G.new(10)
    x_round(game)
    assert_nil game.reset
    assert_equal 10, game.rounds
    assert_equal G::IN_PROGRESS, game.status
    assert_equal 0, game.completed_rounds
    assert_equal 1, game.round_number
    assert_equal R::X, game.round.turn
  end

  def test_reset_with_rounds_changes_format
    x_round(@game)
    assert_nil @game.reset_with_rounds(10)
    assert_equal 10, @game.rounds
    assert_equal G::IN_PROGRESS, @game.status
    assert_equal 0, @game.completed_rounds
    assert_equal 1, @game.round_number
    assert_equal R::X, @game.round.turn

    before = game_snapshot(@game)
    assert_equal G::ROUNDS_OUT_OF_RANGE, @game.reset_with_rounds(0)
    assert_equal before, game_snapshot(@game)
    assert_equal G::ROUNDS_OUT_OF_RANGE, @game.reset_with_rounds(11)
    assert_equal before, game_snapshot(@game)
  end

  def test_one_round_match
    win = G.new(1)
    x_round(win)
    assert_equal G::X_WINS, win.status
    assert_equal 1, win.completed_rounds

    draw = G.new(1)
    draw_round(draw)
    assert_equal G::DRAW, draw.status
  end

  def test_two_round_match_uses_majority
    majority = G.new(2)
    x_round(majority)
    assert_nil majority.next_round
    draw_round(majority)
    assert_equal G::X_WINS, majority.status
    assert_equal [1, 0, 1], [majority.x_wins, majority.o_wins, majority.draws]

    split = G.new(2)
    x_round(split)
    assert_nil split.next_round
    o_round(split)
    assert_equal G::DRAW, split.status
    assert_equal [1, 1, 0], [split.x_wins, split.o_wins, split.draws]
  end

  def test_ten_round_match_clinches_at_six_wins
    game = G.new(10)
    (1..6).each do |round|
      x_round(game)
      if round < 6
        assert_equal G::IN_PROGRESS, game.status
        assert_nil game.next_round
      end
    end

    assert_equal G::X_WINS, game.status
    assert_equal [6, 0, 0], [game.x_wins, game.o_wins, game.draws]
    assert_equal 6, game.completed_rounds
    assert_equal 6, game.round_number
    assert_equal 0, game.remaining_rounds
    assert_nil game.results[6]
  end

  def test_ten_round_match_can_clinch_early_with_draws
    game = G.new(10)
    5.times do
      x_round(game)
      assert_nil game.next_round
    end
    assert_equal G::IN_PROGRESS, game.status

    draw_round(game)
    assert_equal G::X_WINS, game.status
    assert_equal [5, 0, 1], [game.x_wins, game.o_wins, game.draws]
    assert_equal 6, game.completed_rounds
    assert_equal 0, game.remaining_rounds
  end

  def test_status_names_and_outcomes
    x_round(@game)
    assert_equal 'x_wins', @game.round.status_name
    assert_nil @game.next_round
    o_round(@game)
    assert_equal 'o_wins', @game.round.status_name
    assert_nil @game.next_round
    draw_round(@game)
    assert_equal 'draw', @game.round.status_name
    assert_equal 'draw', @game.status_name
  end

  # ---- app wiring ----

  def test_app_plays_a_match_with_keys_and_rejects_double_placement
    app = started_ttt
    app.key(KeyStub.new('1', '1'))
    app.key(KeyStub.new('1', '1'))
    assert_equal 1, app.game.round.ply
    assert_equal R::O, app.game.round.turn
    assert_equal 0, app.game.x_wins

    %w[4 2 5 3].each { |digit| app.key(KeyStub.new(digit, digit)) }
    assert_equal R::X_WINS, app.game.round.status
    assert app.next_enabled?
    app.key(KeyStub.new('n', 'n'))
    assert_equal R::O, app.game.round.turn
    refute app.next_enabled?

    # Round two starts with O; the reference x_round sequence gives X the match.
    %w[4 1 5 2 9 3].each { |digit| app.key(KeyStub.new(digit, digit)) }
    assert_equal G::X_WINS, app.game.status
    refute app.next_enabled?

    app.key(KeyStub.new('r', 'r'))
    assert_equal G::IN_PROGRESS, app.game.status
    assert_equal 3, app.game.rounds
  end

  def test_app_placement_animation_ticks_and_cancels
    Port.ticks = 100
    app = started_ttt
    app.place_at(0)
    assert_equal 0, app.placed_cell
    assert app.placement_animating?
    app.tick
    Port.ticks = 105
    assert app.placement_animating?
    Port.ticks = 118
    refute app.placement_animating?
    app.tick
    assert_equal(-1, app.placed_cell)

    Port.ticks = 200
    app.place_at(1)
    assert app.placement_animating?
    app.new_match
    assert_equal(-1, app.placed_cell)
    refute app.placement_animating?

    Port.ticks = 300
    %w[1 4 2 5 3].each { |digit| app.key(KeyStub.new(digit, digit)) }
    assert_equal R::X_WINS, app.game.round.status
    assert app.placement_animating?
    app.next_round
    assert_equal(-1, app.placed_cell)
    assert_equal R::O, app.game.round.turn
    refute app.placement_animating?

    Port.ticks = 400
    app.place_at(4)
    assert app.placement_animating?
    app.closed
    assert_equal(-1, app.placed_cell)
    refute app.placement_animating?
  end

  def test_app_draws_marks_ghost_winning_line_and_compact_layout
    Port.ticks = 100
    app = started_ttt
    app.place_at(0)
    app.hover(4, -1)
    app.window = Struct.new(:cw, :ch).new(480, 560)
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert_includes canvas.calls.map(&:first), :line
    assert_includes canvas.calls.map(&:first), :circle

    %w[4 2 5 3].each { |digit| app.key(KeyStub.new(digit, digit)) }
    assert_equal 5, app.game.round.ply
    assert_equal R::X_WINS, app.game.round.status
    app.window = Struct.new(:cw, :ch).new(200, 120)
    compact = FakeCanvas.new
    app.draw(compact)
    assert_includes compact.calls.map(&:first), :line
    assert_equal R::X_WINS, app.game.round.status
  end

  def test_app_opens_start_screen_and_computer_replies
    app = TicTacToe.new
    assert app.start_open?
    app.draw(FakeCanvas.new)
    app.key(KeyStub.new('1', '1'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    assert_equal TicTacToe::MODE_COMPUTER, app.mode
    assert_equal 0, app.game.round.ply

    app.key(KeyStub.new('5', '5'))
    cell = 4
    assert_equal R::X, app.game.round.cell(cell)
    assert_equal 2, app.game.round.ply
    assert_equal R::X, app.game.round.turn

    two = TicTacToe.new
    two.key(KeyStub.new('2', '2'))
    Port.ticks += StartScreen::FADE_OUT_TICKS
    two.tick
    refute two.start_open?
    assert_equal TicTacToe::MODE_TWO_PLAYERS, two.mode
  end

  def test_computer_takes_a_win_or_blocks_a_threat
    round = R.new(R::X)
    round.place(0)
    round.place(3)
    round.place(1)
    assert_equal 2, TicTacToeCpu.select_cell(round)

    win = R.new(R::O)
    win.place(4) # O
    win.place(0) # X
    win.place(5) # O
    win.place(1) # X
    assert_equal 3, TicTacToeCpu.select_cell(win)
  end

  private

  def walk_round(round, seen, terminals)
    key = round_snapshot(round)
    return if seen.key?(key)

    seen[key] = true
    if round.over?
      terminals[0] += 1
      return
    end
    round.legal_squares.each do |square|
      next_round = Marshal.load(Marshal.dump(round))
      assert_nil next_round.place(square)
      walk_round(next_round, seen, terminals)
    end
  end
end
