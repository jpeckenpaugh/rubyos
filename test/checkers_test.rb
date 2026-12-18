# Tests of Checkers (apps/checkers.rb) on the host's Ruby:
#   ruby test/checkers_test.rb
# The rule, search and AI expectations below mirror ldlt-checkers (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

# Minimal host stand-ins for the RubyOS kernel classes.
class App
  attr_accessor :window

  def initialize = nil
  def initial_size = [640, 420]
  def width = @window ? @window.cw : initial_size[0]
  def height = @window ? @window.ch : initial_size[1]
  def invalidate = nil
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
  YELLOW = 0xFFFFC145
  ORANGE = 0xFFFF8A3D
  SELECTION = 0x664C9AFF
end

module Gfx
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4
  HUGE = 5

  def self.mix(from, _to, _amount) = from
  def self.alpha(color, alpha) = (color & 0xFFFFFF) | ((alpha & 0xFF) << 24)
end

module Port
  def self.ticks = @ticks || 0

  def self.ticks=(value)
    @ticks = value
  end
end

module UI
  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end

  def self.ellipsis(_canvas, text, _room, _font = Gfx::UI) = text
  def self.focus_ring(_canvas, _x, _y, _w, _h, _r) = nil
end

module RubyOS
  class << self
    attr_accessor :sched
  end

  self.sched = nil
end

class Canvas
  attr_reader :w, :h, :px

  def initialize(w, h, color = 0)
    @w = w
    @h = h
    @px = Array.new(w * h, color)
  end
end

require_relative '../apps/checkers'

CheckersKeyStub = Struct.new(:name, :char)
CheckersMouseStub = Struct.new(:kind, :x, :y, :clicks)
CheckersWindowStub = Struct.new(:cw, :ch)

# Records drawing calls without pixels, for layout and "draw never advances" tests.
class CheckersRecordingCanvas
  attr_reader :calls

  def initialize
    @calls = 0
  end

  def clear(_color) = @calls += 1
  def rrect(*_args) = @calls += 1
  def rrect_line(*_args) = @calls += 1
  def scale(*_args) = @calls += 1
  def fill(*_args) = @calls += 1
  def circle(*_args) = @calls += 1
  def button(*_args) = @calls += 1

  def text(*_args)
    @calls += 1
    0
  end

  def text_center(*_args) = @calls += 1
  def text_w(text, _font = nil) = text.to_s.length * 7
  def font_h(_font = nil) = 14
end

# Runs a cooperative search task one Fiber resume at a time.
class CheckersFakeScheduler
  attr_reader :fibers, :killed

  def initialize(remove_on_kill: true)
    @fibers = {}
    @killed = []
    @next_pid = 1
    @remove_on_kill = remove_on_kill
  end

  def spawn(_name, &body)
    pid = @next_pid
    @next_pid += 1
    @fibers[pid] = Fiber.new { body.call }
    pid
  end

  def kill(pid)
    @killed << pid
    @fibers[pid] = nil if @remove_on_kill
  end

  def step_all
    @fibers.each_value do |fiber|
      fiber.resume if fiber&.alive?
    end
  end

  def drain(limit = 500)
    limit.times do
      step_all
      yield if block_given?
    end
  end
end

# Shared helpers for the Checkers tests.
module CheckersTestHelpers
  S = CheckersState
  AI = CheckersAI
  KeyStub = CheckersKeyStub
  MouseStub = CheckersMouseStub
  WindowStub = CheckersWindowStub

  def setup
    RubyOS.sched = nil
    Port.ticks = 0
  end

  def teardown
    RubyOS.sched = nil
    Port.ticks = 0
  end

  def empty_board
    Array.new(32, CheckersState::EMPTY)
  end

  def state_with(board, turn, half = 0)
    state = CheckersState.new
    state.board = board
    state.turn = turn
    state.half_moves_no_progress = half
    state.move_count = 0
    state.must_continue_from = nil
    state.winner = 0
    state
  end

  def state_snapshot(state)
    [state.board.dup, state.turn, state.must_continue_from, state.half_moves_no_progress,
     state.move_count, state.winner]
  end

  def move_tuple(move)
    [move.from, move.to, move.is_jump, move.captured]
  end

  def legal_tuples(state)
    state.legal_moves.map { |move| move_tuple(move) }
  end

  def make_app
    app = Checkers.new
    app.start_game(1)
    app
  end

  def play_human(app, from, to)
    app.handle_cell(from)
    app.handle_cell(to)
  end

  def assert_rejected_hop(state, from, to)
    before = state_snapshot(state)
    rejected = state.apply_hop(from, to)
    refute rejected.valid?
    refute rejected.is_jump
    refute rejected.crowned
    refute rejected.can_continue_jump
    refute rejected.turn_complete
    assert_equal before, state_snapshot(state)
  end
end

class CheckersTest < Minitest::Test
  include CheckersTestHelpers

  # ---- rules ----

  def test_initial_position_and_coordinate_mapping
    state = S.new
    assert_equal S::PLAYER_RED, state.turn
    assert_equal [12, 12], state.piece_counts
    assert_equal [0, 0], state.king_counts
    assert_equal 0, state.winner
    assert_equal 0, state.half_moves_no_progress
    assert_equal 0, state.move_count
    assert_nil state.must_continue_from
    assert_equal S::BLACK_MAN, state.board[0]
    assert_equal S::BLACK_MAN, state.board[11]
    assert_equal S::EMPTY, state.board[12]
    assert_equal S::EMPTY, state.board[19]
    assert_equal S::RED_MAN, state.board[20]
    assert_equal S::RED_MAN, state.board[31]
    assert_equal 150_040_555, state.state_hash
    assert_equal 0, S.evaluate_board(state.board, S::PLAYER_RED)
    assert_equal 0, S.evaluate_board(state.board, S::PLAYER_BLACK)

    expected = [[20, 16], [21, 16], [21, 17], [22, 17], [22, 18], [23, 18], [23, 19]]
    assert_equal(expected, legal_tuples(state).map { |move| move[0, 2] })
    assert(state.legal_moves.all? { |move| !move.is_jump && move.captured == 255 })

    32.times do |sq|
      row, col = S.index_to_coord(sq)
      assert S.dark_square?(row, col)
      assert_equal sq, S.coord_to_index(row, col)
      assert_equal sq + 1, S.index_to_notation(sq)
      assert_equal sq, S.notation_to_index(sq + 1)
    end
    assert_nil S.coord_to_index(0, 0)
    assert_nil S.notation_to_index(0)
    assert_nil S.notation_to_index(33)
  end

  def test_step_transition_hash_evaluation_and_rejections
    state = S.new
    result = state.apply_hop(20, 16)
    assert result.valid?
    assert_equal false, result.is_jump
    assert_equal false, result.crowned
    assert_equal false, result.can_continue_jump
    assert_equal true, result.turn_complete
    assert_equal S::PLAYER_BLACK, state.turn
    assert_equal S::EMPTY, state.board[20]
    assert_equal S::RED_MAN, state.board[16]
    assert_equal 1, state.move_count
    assert_equal 0, state.half_moves_no_progress
    assert_equal 1_524_181_545, state.state_hash
    assert_equal 13, S.evaluate_board(state.board, S::PLAYER_RED)
    assert_equal(-13, S.evaluate_board(state.board, S::PLAYER_BLACK))

    [[21, 17], [3, 7], [20, 16], [99, 1], [-1, 4], [12, 16]].each do |from, to|
      assert_rejected_hop(state, from, to)
    end
  end

  def test_mandatory_capture_excludes_ordinary_steps
    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    state = state_with(board, S::PLAYER_RED)
    assert_equal 32_431_245, state.state_hash
    assert_equal [[22, 13, true, 17]], legal_tuples(state)

    assert_rejected_hop(state, 27, 23)
    assert_equal 0, state.move_count

    first = state.apply_hop(22, 13)
    assert first.valid?
    assert first.is_jump
    refute first.crowned
    assert first.can_continue_jump
    refute first.turn_complete
    assert_equal 13, state.must_continue_from
    assert_equal S::PLAYER_RED, state.turn
    assert_equal 0, state.move_count
    assert_equal 0, state.half_moves_no_progress
    assert_equal [[13, 6, true, 9]], legal_tuples(state)
    assert_equal S::EMPTY, state.board[17]
  end

  def test_chained_jump_forces_same_piece_and_completes_turn
    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    state = state_with(board, S::PLAYER_RED)
    assert state.apply_hop(22, 13).valid?
    before = state_snapshot(state)
    [[22, 13], [27, 23], [13, 5]].each do |from, to|
      refute state.apply_hop(from, to).valid?
      assert_equal before, state_snapshot(state)
    end

    second = state.apply_hop(13, 6)
    assert second.valid?
    assert second.is_jump
    assert second.turn_complete
    refute second.can_continue_jump
    assert_nil state.must_continue_from
    assert_equal S::PLAYER_BLACK, state.turn
    assert_equal 1, state.move_count
    assert_equal 0, state.half_moves_no_progress
    assert_equal 1, state.winner
    assert_empty state.legal_moves
    refute state.apply_hop(13, 6).valid?
  end

  def test_jump_to_promotion_row_crowns_and_ends_turn
    board = empty_board
    board[9] = S::RED_MAN
    board[5] = S::BLACK_MAN
    board[4] = S::BLACK_MAN
    state = state_with(board, S::PLAYER_RED)
    assert_equal [[9, 0, true, 5]], legal_tuples(state)
    refute state.apply_hop(9, 5).valid?

    result = state.apply_hop(9, 0)
    assert result.valid?
    assert result.is_jump
    assert result.crowned
    refute result.can_continue_jump
    assert result.turn_complete
    assert_equal S::RED_KING, state.board[0]
    assert_equal S::EMPTY, state.board[9]
    assert_equal S::EMPTY, state.board[5]
    assert_equal S::BLACK_MAN, state.board[4]
    assert_equal S::PLAYER_BLACK, state.turn
    assert_nil state.must_continue_from
    assert_equal 1, state.move_count
    assert_equal [[4, 8, false, 255]], legal_tuples(state)

    # The same crowning rule for Black jumping onto its promotion row.
    board = empty_board
    board[21] = S::BLACK_MAN
    board[25] = S::RED_MAN
    board[0] = S::RED_KING
    state = state_with(board, S::PLAYER_BLACK)
    result = state.apply_hop(21, 30)
    assert result.valid?
    assert result.crowned
    refute result.can_continue_jump
    assert result.turn_complete
    assert_equal S::BLACK_KING, state.board[30]
    assert_equal S::PLAYER_RED, state.turn
  end

  def test_crowning_step_and_blocked_outcome
    board = empty_board
    board[4] = S::RED_MAN
    board[31] = S::BLACK_MAN
    state = state_with(board, S::PLAYER_RED)
    result = state.apply_hop(4, 0)
    assert result.valid?
    assert result.crowned
    assert result.turn_complete
    assert_equal S::RED_KING, state.board[0]
    assert_equal S::PLAYER_BLACK, state.turn
    # Black's only man is on the last rank with no moves: Red wins.
    assert_equal 1, state.winner
    assert_empty state.legal_moves

    blocked = empty_board
    blocked[0] = S::BLACK_MAN
    blocked[4] = S::RED_MAN
    blocked[5] = S::RED_MAN
    blocked[9] = S::RED_MAN
    assert_equal 1, S.game_over(blocked, S::PLAYER_BLACK, 0)

    cornered = empty_board
    cornered[0] = S::RED_MAN
    cornered[31] = S::BLACK_MAN
    assert_equal 2, S.game_over(cornered, S::PLAYER_RED, 0)
  end

  def test_king_moves_both_directions_and_jumps
    board = empty_board
    board[14] = S::RED_KING
    board[8] = S::BLACK_KING
    assert_equal [[9, 10, 17, 18], [4, 5, 12, 13]],
                 [S.piece_steps(board, 14, S::PLAYER_RED).map(&:to),
                  S.piece_steps(board, 8, S::PLAYER_BLACK).map(&:to)]

    board = empty_board
    board[14] = S::RED_MAN
    board[8] = S::BLACK_MAN
    assert_equal [9, 10], S.piece_steps(board, 14, S::PLAYER_RED).map(&:to)
    assert_equal [12, 13], S.piece_steps(board, 8, S::PLAYER_BLACK).map(&:to)

    board = empty_board
    board[14] = S::RED_KING
    board[9] = S::BLACK_MAN
    board[25] = S::BLACK_MAN
    board[30] = S::RED_MAN
    state = state_with(board, S::PLAYER_RED)
    assert_equal [[14, 5, true, 9], [30, 21, true, 25]], legal_tuples(state)
    result = state.apply_hop(14, 5)
    assert result.valid?
    assert result.is_jump
    assert result.turn_complete
    assert_equal S::RED_KING, state.board[5]
    assert_equal S::EMPTY, state.board[9]
    assert_equal S::PLAYER_BLACK, state.turn
  end

  def test_no_progress_counter_and_draw
    board = empty_board
    board[24] = S::RED_KING
    board[0] = S::BLACK_KING
    state = state_with(board, S::PLAYER_RED, 79)
    result = state.apply_hop(24, 21)
    assert result.valid?
    assert_equal 80, state.half_moves_no_progress
    assert_equal 3, state.winner
    refute state.apply_hop(0, 5).valid?

    board = empty_board
    board[24] = S::RED_KING
    board[0] = S::BLACK_KING
    state = state_with(board, S::PLAYER_RED, 50)
    assert state.apply_hop(24, 21).valid?
    assert_equal 51, state.half_moves_no_progress
    assert state.apply_hop(0, 5).valid?
    assert_equal 52, state.half_moves_no_progress
    assert_equal S::PLAYER_RED, state.turn

    # A man advance resets the counter, even at 79.
    board = empty_board
    board[20] = S::RED_MAN
    board[24] = S::RED_KING
    board[0] = S::BLACK_KING
    board[31] = S::BLACK_MAN
    state = state_with(board, S::PLAYER_RED, 79)
    assert state.apply_hop(20, 16).valid?
    assert_equal 0, state.half_moves_no_progress
    assert_equal 0, state.winner

    # A completed jump also resets it.
    board = empty_board
    board[22] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[0] = S::BLACK_KING
    state = state_with(board, S::PLAYER_RED, 50)
    assert state.apply_hop(22, 13).valid?
    assert_equal 0, state.half_moves_no_progress

    # Draw wins over the material check once the counter reaches 80.
    board = empty_board
    board[20] = S::RED_MAN
    assert_equal 3, S.game_over(board, S::PLAYER_RED, 80)
    assert_equal 1, S.game_over(board, S::PLAYER_RED, 0)
  end

  def test_move_ordering_and_evaluation
    assert_equal 10, S.move_order_score(CheckersMove.new(0, 14, false, 255)) # center
    assert_equal 0, S.move_order_score(CheckersMove.new(0, 16, false, 255)) # interior, not center
    assert_equal(-5, S.move_order_score(CheckersMove.new(0, 4, false, 255))) # edge

    moves = [
      CheckersMove.new(20, 16, false, 255), # score 0
      CheckersMove.new(24, 21, false, 255), # score 10
      CheckersMove.new(22, 8, false, 255),  # score 0
      CheckersMove.new(23, 23, false, 255)  # score 0
    ]
    S.order_step_moves(moves)
    assert_equal [24, 20, 22, 23], moves.map(&:from)

    board = empty_board
    board[21] = S::RED_MAN # center: 100 + 2*5 + 10 = 120
    board[14] = S::BLACK_KING # center: 180 + 10 = 190
    assert_equal(-70, S.evaluate_board(board, S::PLAYER_RED))
    assert_equal 70, S.evaluate_board(board, S::PLAYER_BLACK)
  end

  # ---- search and AI ----

  def test_reference_ai_choices
    state = S.new
    assert_equal [20, 16], move_tuple(AI.select_best_move(state, AI::EASY, 0))[0, 2]
    assert_equal [23, 18], move_tuple(AI.select_best_move(state, AI::EASY, 42))[0, 2]
    assert_equal [23, 18], move_tuple(AI.select_best_move(state, AI::MEDIUM, 0))[0, 2]
    assert_equal [23, 18], move_tuple(AI.select_best_move(state, AI::HARD, 0))[0, 2]

    after = S.new
    after.apply_hop(20, 16)
    assert_equal [8, 13], move_tuple(AI.select_best_move(after, AI::EASY, 0))[0, 2]
    assert_equal [10, 14], move_tuple(AI.select_best_move(after, AI::HARD, 0))[0, 2]

    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    chain = state_with(board, S::PLAYER_RED)
    assert_equal [22, 13, true, 17], move_tuple(AI.select_best_move(chain, AI::EASY, 0))
    assert_equal [22, 13, true, 17], move_tuple(AI.select_best_move(chain, AI::MEDIUM, 0))
  end

  def test_full_ai_turns_include_chained_jumps
    state = S.new
    record = AI.select_full_ai_turn(state, AI::EASY)
    assert_equal [23, 18], record.path
    assert_equal 2, record.hop_len
    refute record.is_jump
    assert_equal S::PLAYER_BLACK, state.turn
    assert_equal 1, state.move_count

    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    chain = state_with(board, S::PLAYER_RED)
    record = AI.select_full_ai_turn(chain, AI::EASY)
    assert_equal [22, 13, 6], record.path
    assert_equal 3, record.hop_len
    assert record.is_jump
    assert_equal S::PLAYER_BLACK, chain.turn
    assert_equal 1, chain.winner
    assert_equal 1, chain.move_count

    board = empty_board
    board[6] = S::BLACK_MAN
    board[10] = S::RED_MAN
    board[18] = S::RED_MAN
    board[31] = S::RED_MAN
    jump = state_with(board, S::PLAYER_BLACK)
    record = AI.select_full_ai_turn(jump, AI::MEDIUM)
    assert_equal [6, 15, 22], record.path
    assert_equal 3, record.hop_len
    assert record.is_jump
    assert_equal S::PLAYER_RED, jump.turn
    assert_equal S::EMPTY, jump.board[10]
    assert_equal S::EMPTY, jump.board[18]
    assert_equal S::BLACK_MAN, jump.board[22]
  end

  def test_search_exploring_and_undo_restores_every_field
    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    board[4] = S::BLACK_MAN
    board[14] = S::RED_KING
    state = state_with(board, S::PLAYER_RED)
    state.half_moves_no_progress = 37
    state.move_count = 9
    state.must_continue_from = nil
    before = state_snapshot(state)

    # Exploring every legal hop with the pure board helpers restores the board.
    state.legal_moves.each do |move|
      board_before = state.board.dup
      record = S.apply_move_in_place(state.board, move)
      refute_equal board_before, state.board
      assert S.red?(record.prev_piece) || S.black?(record.prev_piece)
      S.undo_move_in_place(state.board, move, record)
      assert_equal board_before, state.board
      assert_equal before, state_snapshot(state)
    end

    # The search explores on its own copy and leaves every state field alone.
    AI.select_best_move(state, AI::EASY, 0)
    AI.select_best_move(state, AI::MEDIUM, 0)
    assert_equal before, state_snapshot(state)

    copy = state.copy
    AI.select_full_ai_turn(copy, AI::EASY)
    assert_equal before, state_snapshot(state)
    refute_equal before, state_snapshot(copy)

    # Crowning and capture fields are restored by an undo too.
    crown_board = empty_board
    crown_board[9] = S::RED_MAN
    crown_board[5] = S::BLACK_MAN
    crown_state = state_with(crown_board, S::PLAYER_RED)
    move = crown_state.legal_moves[0]
    saved = crown_board.dup
    record = S.apply_move_in_place(crown_board, move)
    assert_equal S::RED_KING, crown_board[move.to]
    assert record.crowned
    assert_equal S::BLACK_MAN, record.captured_piece
    assert_equal S::RED_MAN, record.prev_piece
    S.undo_move_in_place(crown_board, move, record)
    assert_equal saved, crown_board
  end

  # ---- app wiring and interaction ----

  def test_app_mouse_selection_hover_and_reset
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    assert_equal Checkers::MODE_TWO_PLAYERS, app.mode

    # Clicking outside the board does nothing.
    before = state_snapshot(app.game)
    app.mouse(MouseStub.new('down', 2, 2, 1))
    assert_equal before, state_snapshot(app.game)
    assert_equal(-1, app.selected)

    # Click a red piece then its legal destination.
    x20, y20 = app.cell_center(20)
    x16, y16 = app.cell_center(16)
    app.mouse(MouseStub.new('down', x20 + 2, y20 + 2, 1))
    assert_equal 20, app.selected
    app.mouse(MouseStub.new('down', x16 + 2, y16 + 2, 1))
    assert_equal S::PLAYER_BLACK, app.game.turn
    assert_equal 1, app.game.move_count
    assert_equal(-1, app.selected)

    # Two players: Black can move too. 8 -> 12 is a legal step after 20 -> 16.
    play_human(app, 8, 12)
    assert_equal S::PLAYER_RED, app.game.turn

    # Hover clears when the pointer leaves.
    app.mouse(MouseStub.new('move', x20 + 2, y20 + 2, 0))
    app.mouse(MouseStub.new('leave', -1, -1, 0))
    assert_equal(-1, app.instance_variable_get(:@hot_button))
  end

  def test_app_keyboard_and_mode_controls
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    app.key(KeyStub.new('enter', "\n"))
    assert_equal 20, app.selected
    app.key(KeyStub.new('esc', ''))
    assert_equal(-1, app.selected)
    app.key(KeyStub.new('enter', "\n"))
    app.key(KeyStub.new('up', ''))
    assert_equal 16, app.cursor
    app.key(KeyStub.new('enter', "\n"))
    assert_equal 1, app.game.move_count
    assert_equal S::PLAYER_BLACK, app.game.turn

    app.key(KeyStub.new('n', 'n'))
    assert_equal 0, app.game.move_count
    assert_equal S::PLAYER_RED, app.game.turn
    assert_equal 20, app.cursor

    app.key(KeyStub.new('m', 'm'))
    assert_equal Checkers::MODE_COMPUTER, app.mode
    assert_equal 0, app.game.move_count
    app.key(KeyStub.new('m', 'm'))
    assert_equal Checkers::MODE_TWO_PLAYERS, app.mode
  end

  def test_app_multi_jump_keeps_piece_selected
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    app.instance_variable_set(:@game, state_with(board, S::PLAYER_RED))

    app.handle_cell(22)
    assert_equal 22, app.selected
    assert_equal [13], app.legal_destinations(22)
    app.handle_cell(13)
    assert_equal 13, app.selected
    assert_equal [6], app.legal_destinations(13)
    # Clicking the other piece does not switch selection during a multi-jump.
    app.handle_cell(27)
    assert_equal 13, app.selected
    assert_equal S::PLAYER_RED, app.game.turn
    app.handle_cell(6)
    assert_equal(-1, app.selected)
    assert_equal S::PLAYER_BLACK, app.game.turn
    assert_equal 1, app.game.winner
  end

  def test_app_ignores_human_moves_during_computer_turn_and_draw_does_not_search
    scheduler = CheckersFakeScheduler.new
    RubyOS.sched = scheduler
    app = make_app
    play_human(app, 20, 16)
    assert app.searching?
    assert_equal S::PLAYER_BLACK, app.game.turn
    assert_equal 1, app.game.move_count
    snapshot = state_snapshot(app.game)

    # Drawing while the computer thinks never advances or runs the search.
    canvas = CheckersRecordingCanvas.new
    app.draw(canvas)
    assert app.searching?
    assert_equal snapshot, state_snapshot(app.game)
    assert_operator canvas.calls, :>, 0

    # Human input is refused while it is the computer's turn.
    app.handle_cell(3)
    app.key(KeyStub.new('enter', "\n"))
    assert_equal snapshot, state_snapshot(app.game)
    assert_equal 'Wait for the computer.', app.message

    scheduler.drain(60) { break unless app.searching? }
    refute app.searching?
    assert_equal S::PLAYER_RED, app.game.turn
    assert_equal 2, app.game.move_count
    assert_equal(-1, app.selected)
  end

  def test_app_cancel_search_on_new_game_and_close
    scheduler = CheckersFakeScheduler.new(remove_on_kill: false) # kill records only; ticker cancellation must stop it
    RubyOS.sched = scheduler
    app = make_app
    play_human(app, 20, 16)
    assert app.searching?
    pid = app.instance_variable_get(:@search_pid)
    assert_operator pid, :>, 0

    app.new_game
    refute app.searching?
    assert_equal [pid], scheduler.killed
    assert_equal S::PLAYER_RED, app.game.turn
    assert_equal 0, app.game.move_count
    # Resuming the cancelled task must not touch the fresh game.
    scheduler.step_all
    assert_equal 0, app.game.move_count
    assert_equal S::PLAYER_RED, app.game.turn
    refute app.searching?

    # Closing cancels pending work too.
    play_human(app, 20, 16)
    assert app.searching?
    app.closed
    refute app.searching?
    app = make_app
    assert_equal 0, app.game.move_count
    assert_equal S::PLAYER_RED, app.game.turn
  end

  def test_two_windows_grid_size_draw_and_reopen
    app_a = make_app
    app_b = make_app
    app_a.choose_mode(Checkers::MODE_TWO_PLAYERS)
    app_b.choose_mode(Checkers::MODE_TWO_PLAYERS)
    play_human(app_a, 20, 16)
    assert_equal 1, app_a.game.move_count
    assert_equal 0, app_b.game.move_count
    assert_equal S::PLAYER_RED, app_b.game.turn

    canvas = CheckersRecordingCanvas.new
    app_b.draw(canvas)
    before = state_snapshot(app_b.game)
    app_b.window = WindowStub.new(200, 120)
    app_b.resized(200, 120)
    app_b.draw(canvas)
    assert_equal before, state_snapshot(app_b.game)
    assert_operator canvas.calls, :>, 10
    app_b.mouse(MouseStub.new('down', 0, 0, 1))
    assert_equal before, state_snapshot(app_b.game)

    app_a.closed
    reopened = make_app
    assert_equal 0, reopened.game.move_count
    assert_equal S::PLAYER_RED, reopened.game.turn
  end
end

class CheckersVisualTest < Minitest::Test
  include CheckersTestHelpers

  # ---- visual animation helper and cancellation ----

  def test_animation_helper_samples_each_hop_and_captures
    path = [22, 13, 6]
    captures = CheckersAnimation.captures_for(path)
    assert_equal [17, 9], captures
    assert_equal(-1, CheckersAnimation.captured_between(20, 16))

    anim = CheckersAnimation.new(path, captures, S::RED_MAN, 100, 16)
    assert_equal 2, anim.hops
    assert_equal 32, anim.total_ticks
    assert_equal 6, anim.destination
    refute anim.done?(131)
    assert anim.done?(132)

    assert_equal 0, anim.hop_at(100)
    assert_equal 0, anim.hop_at(115)
    assert_equal 1, anim.hop_at(116)
    assert_equal 1, anim.hop_at(200)
    assert_equal 22, anim.from_at(100)
    assert_equal 13, anim.to_at(100)
    assert_equal 17, anim.captured_at(100)
    assert_equal 13, anim.from_at(120)
    assert_equal 6, anim.to_at(120)
    assert_equal 9, anim.captured_at(120)
    assert_in_delta 0.5, anim.progress_at(108), 0.001
    assert_in_delta 0.5, anim.progress_at(124), 0.001
    assert_in_delta 1.0, anim.progress_at(200), 0.001
  end

  def test_app_animation_tick_completion_and_cancellation
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    play_human(app, 20, 16)
    anim = app.instance_variable_get(:@anim)
    refute_nil anim
    assert_equal 16, anim.destination
    assert_equal 20, app.instance_variable_get(:@anim_from)
    assert_equal 16, app.instance_variable_get(:@anim_to)

    canvas = CheckersRecordingCanvas.new
    app.draw(canvas)
    assert_operator canvas.calls, :>, 0
    assert_equal 1, app.game.move_count # logic already applied before the tween ends

    Port.ticks = 8
    app.tick
    refute_nil app.instance_variable_get(:@anim)
    assert_in_delta 0.5, app.instance_variable_get(:@anim_progress), 0.001
    Port.ticks = 16
    app.tick
    assert_nil app.instance_variable_get(:@anim)
    assert_equal(-1, app.instance_variable_get(:@anim_from))
    assert_equal 1, app.game.move_count

    # New Game, mode changes and closing cancel a pending tween.
    play_human(app, 8, 12)
    refute_nil app.instance_variable_get(:@anim)
    app.new_game
    assert_nil app.instance_variable_get(:@anim)
    play_human(app, 20, 16)
    refute_nil app.instance_variable_get(:@anim)
    app.choose_mode(Checkers::MODE_COMPUTER)
    assert_nil app.instance_variable_get(:@anim)
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    play_human(app, 20, 16)
    refute_nil app.instance_variable_get(:@anim)
    app.closed
    assert_nil app.instance_variable_get(:@anim)
  end

  def test_app_multi_jump_animation_replaces_with_next_hop
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    board = empty_board
    board[22] = S::RED_MAN
    board[27] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[9] = S::BLACK_MAN
    app.instance_variable_set(:@game, state_with(board, S::PLAYER_RED))

    app.handle_cell(22)
    app.handle_cell(13)
    first = app.instance_variable_get(:@anim)
    refute_nil first
    assert_equal [22, 13], first.path
    assert_equal [17], first.captures
    app.handle_cell(6)
    second = app.instance_variable_get(:@anim)
    refute_nil second
    assert_equal [13, 6], second.path
    assert_equal [9], second.captures
    assert_equal 9, app.instance_variable_get(:@anim_captured)
  end

  def test_app_animation_walks_a_multi_hop_path
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    app.start_animation([22, 13, 6], S::RED_MAN)
    assert_equal 13, app.instance_variable_get(:@anim_to)
    assert_equal 17, app.instance_variable_get(:@anim_captured)

    Port.ticks = 12
    app.tick
    assert_equal 13, app.instance_variable_get(:@anim_to)
    assert_in_delta 0.75, app.instance_variable_get(:@anim_progress), 0.001
    canvas = CheckersRecordingCanvas.new
    app.draw(canvas)
    assert_in_delta 0.75, app.instance_variable_get(:@anim_progress), 0.001

    Port.ticks = 20
    app.tick
    assert_equal 6, app.instance_variable_get(:@anim_to)
    assert_equal 9, app.instance_variable_get(:@anim_captured)
    assert_in_delta 0.25, app.instance_variable_get(:@anim_progress), 0.001

    Port.ticks = 32
    app.tick
    assert_nil app.instance_variable_get(:@anim)
  end

  def test_compact_and_capture_notice_draw_paths
    app = make_app
    app.choose_mode(Checkers::MODE_TWO_PLAYERS)
    app.window = WindowStub.new(200, 120)
    board = empty_board
    board[22] = S::RED_MAN
    board[17] = S::BLACK_MAN
    board[31] = S::BLACK_KING
    app.instance_variable_set(:@game, state_with(board, S::PLAYER_RED))
    app.handle_cell(22)
    assert app.capture_notice?
    canvas = CheckersRecordingCanvas.new
    app.draw(canvas)
    assert_operator canvas.calls, :>, 10
    Port.ticks = 20
    app.tick
    assert_operator app.instance_variable_get(:@pulse), :>, 0
  end
end

class CheckersWiringTest < Minitest::Test
  include CheckersTestHelpers

  def test_app_metadata_and_registry_wiring
    app = make_app
    assert_equal 'Checkers', app.title
    assert_equal '●', app.icon_glyph
    assert_equal [480, 580], app.initial_size
    assert_equal Checkers::MODE_COMPUTER, app.mode
    assert_equal CheckersState.new.board, app.game.board
    assert_equal 20, app.cursor

    registry = File.read(File.expand_path('../apps/registry.rb', __dir__))
    assert_includes registry, "require_relative 'checkers'"
    assert_includes registry, "'Checkers'"
    assert_includes registry, "when 'Checkers' then Checkers.new"
    readme = File.read(File.expand_path('../README.md', __dir__))
    assert_includes readme, '| Lodolite Games |'
  end

  def test_app_opens_start_screen_and_both_modes_start_fresh
    app = Checkers.new
    assert app.start_open?
    assert_equal Checkers::MODE_COMPUTER, app.mode
    app.draw(CheckersRecordingCanvas.new)

    app.key(KeyStub.new('2', '2'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    assert_equal Checkers::MODE_TWO_PLAYERS, app.mode
    assert_equal 0, app.game.move_count
    app.key(KeyStub.new('m', 'm'))
    assert_equal Checkers::MODE_COMPUTER, app.mode

    two = Checkers.new
    two.key(KeyStub.new('1', '1'))
    Port.ticks += StartScreen::FADE_OUT_TICKS
    two.tick
    refute two.start_open?
    assert_equal Checkers::MODE_COMPUTER, two.mode
  end
end
