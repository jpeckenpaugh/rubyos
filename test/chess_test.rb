# Tests of Chess (apps/chess.rb) on the host's Ruby 3.4:
#   ruby test/chess_test.rb
# The rule, perft, state-hash and search fixtures mirror ldlt-chess 0.1.3
# (commit b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
# Measured on host Ruby 3.4 (seven sampled positions, depth 2, budget 8):
# slowest full computer turn ~203 ms; 16-60 slices per turn; worst slice
# ~1 ms; worst budgeted tick ~12 ms.
require 'minitest/autorun'

class App
  attr_accessor :window

  def invalidate; end
  def width = @window ? @window.cw : 620
  def height = @window ? @window.ch : 580
end

module UI
  def self.inside?(rect, x, y)
    x >= rect[0] && x < rect[0] + rect[2] && y >= rect[1] && y < rect[1] + rect[3]
  end
end

module Port
  def self.ticks = @ticks || 0

  def self.ticks=(value)
    @ticks = value
  end
end

module Gfx
  def self.alpha(color, alpha) = (color & 0xFFFFFF) | (alpha << 24)
end

class ChessRecordingCanvas
  attr_reader :calls

  def initialize
    @calls = []
  end

  def circle(cx, cy, radius, color) = @calls << [:circle, cx, cy, radius, color]
  def rrect(x, y, w, h, radius, color) = @calls << [:rrect, x, y, w, h, radius, color]
  def tri(x0, y0, x1, y1, x2, y2, color) = @calls << [:tri, x0, y0, x1, y1, x2, y2, color]
  def line(x0, y0, x1, y1, color) = @calls << [:line, x0, y0, x1, y1, color]
end

require_relative '../apps/chess'

module ChessVisualTests
  S = ChessState

  def test_animation_easing_and_completion
    anim = ChessAnimation.new(ChessMove.new(12, 20), white(S::PIECE_PAWN),
                              -1, S::EMPTY, -1, -1, S::EMPTY, 100)
    assert_equal 0, anim.eased(100)
    assert_operator anim.eased(104), :>, 90
    assert_operator anim.eased(109), :>, 128
    assert_operator anim.eased(109), :<, 256
    assert_equal 256, anim.eased(118)
    assert_equal 256, anim.eased(300)
    refute anim.done?(117)
    assert anim.done?(118)
  end

  def test_app_move_animation_and_last_move_lifecycle
    app = started_chess
    Port.ticks = 50
    app.click_square(12)
    app.click_square(20)
    anim = app.animation
    refute_nil anim
    assert_equal [12, 20], [anim.move.from, anim.move.to]
    assert_equal white(S::PIECE_PAWN), anim.piece
    assert_equal white(S::PIECE_PAWN), app.state.board[20] # rules apply at once
    assert_equal [12, 20], [app.last_move.from, app.last_move.to]
    assert_equal 0, anim.eased(Port.ticks)
    Port.ticks = 59
    app.tick
    refute_nil app.animation
    Port.ticks = 68
    app.tick
    assert_nil app.animation
    assert_equal white(S::PIECE_PAWN), app.state.board[20]
  end

  def test_app_animation_metadata_for_capture_castling_and_promotion
    app = started_chess
    capture_state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                                 12 => white(S::PIECE_PAWN), 21 => black(S::PIECE_PAWN) })
    app.instance_variable_set(:@state, capture_state)
    app.refresh_legal_moves
    app.click_square(12)
    app.click_square(21)
    anim = app.animation
    refute_nil anim
    assert_equal 21, anim.captured_square
    assert_equal black(S::PIECE_PAWN), anim.captured_piece

    castle_state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                                7 => white(S::PIECE_ROOK) },
                              S::COLOR_WHITE, castling: S::CASTLE_WHITE_KINGSIDE)
    app.instance_variable_set(:@state, castle_state)
    app.refresh_legal_moves
    app.click_square(4)
    app.click_square(6)
    anim = app.animation
    refute_nil anim
    assert_equal [7, 5], [anim.rook_from, anim.rook_to]
    assert_equal white(S::PIECE_ROOK), anim.rook_piece

    promo_state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                               48 => white(S::PIECE_PAWN) })
    app.instance_variable_set(:@state, promo_state)
    app.refresh_legal_moves
    app.click_square(48)
    app.click_square(56)
    app.key(move_key('q', 'q'))
    anim = app.animation
    refute_nil anim
    assert_equal white(S::PIECE_PAWN), anim.piece
    assert_equal 56, anim.move.to
    assert_equal white(S::PIECE_QUEEN), app.state.board[56]
  end

  def test_app_animation_cancels_on_new_game_mode_switch_and_close
    app = started_chess
    app.click_square(12)
    app.click_square(20)
    refute_nil app.animation
    app.new_game
    assert_nil app.animation
    assert_nil app.last_move

    app.click_square(12)
    app.click_square(20)
    refute_nil app.animation
    app.toggle_mode
    assert_nil app.animation

    closing = started_chess
    closing.click_square(12)
    closing.click_square(20)
    refute_nil closing.animation
    closing.closed
    assert_nil closing.animation
  end

  def test_app_computer_move_starts_animation
    app = started_chess
    app.click_square(12)
    app.click_square(28)
    app.toggle_mode
    steps = 0
    while app.thinking? && steps < 200
      app.tick
      steps += 1
    end
    refute app.thinking?
    refute_nil app.animation
    refute_nil app.last_move
    assert_equal app.last_move.to, app.animation.move.to
  end

  def test_vector_pieces_draw_all_types_at_sizes_and_fade
    kinds = [S::PIECE_PAWN, S::PIECE_KNIGHT, S::PIECE_BISHOP,
             S::PIECE_ROOK, S::PIECE_QUEEN, S::PIECE_KING]
    signatures = []
    kinds.each do |kind|
      [white(kind), black(kind)].each do |piece|
        canvas = ChessRecordingCanvas.new
        ChessPieces.draw(canvas, piece, 10, 20, 48)
        assert_operator canvas.calls.size, :>=, 4
        canvas.calls.each do |call|
          assert call.drop(1).all?(Integer), "non-integer canvas argument in #{call.inspect}"
        end
        signatures << canvas.calls if S.white_piece?(piece)
      end
    end
    assert_equal kinds.size, signatures.uniq.size

    tiny = ChessRecordingCanvas.new
    ChessPieces.draw(tiny, white(S::PIECE_KING), 0, 0, 7)
    assert_equal 2, tiny.calls.size

    faded = ChessRecordingCanvas.new
    ChessPieces.draw(faded, black(S::PIECE_QUEEN), 0, 0, 40, 128)
    assert_equal 128, faded.calls[0][-1] >> 24
  end

  def test_piece_layout_centers_and_scales_pawn_smaller_than_majors
    kinds = [S::PIECE_PAWN, S::PIECE_KNIGHT, S::PIECE_BISHOP,
             S::PIECE_ROOK, S::PIECE_QUEEN, S::PIECE_KING]
    boxes = {}
    kinds.each do |kind|
      box = ChessPieces.layout(kind, 100, 200, 60)
      assert_operator (((2 * box[0]) + box[2]) - ((2 * 100) + 60)).abs, :<=, 1
      assert_operator (((2 * box[1]) + box[2]) - ((2 * 200) + 60)).abs, :<=, 1
      assert_operator box[2], :>, 0
      boxes[kind] = box
    end
    pawn = boxes[S::PIECE_PAWN][2]
    major = boxes[S::PIECE_KING][2]
    assert_operator pawn * 100, :>=, major * 68
    assert_operator pawn * 100, :<=, major * 78
    (kinds - [S::PIECE_PAWN]).each do |kind|
      assert_operator boxes[kind][2], :>, pawn
    end
    assert_operator boxes[S::PIECE_QUEEN][2], :>=, boxes[S::PIECE_BISHOP][2]
  end

  def test_piece_shading_uses_layered_tones_and_survives_small_sizes
    [white(S::PIECE_KING), black(S::PIECE_QUEEN)].each do |piece|
      canvas = ChessRecordingCanvas.new
      ChessPieces.draw(canvas, piece, 4, 4, 48)
      assert_operator canvas.calls.size, :>, 20
      colors = canvas.calls.map { |call| call[-1] }
      assert_operator colors.uniq.size, :>=, 4
      assert(colors.any? { |color| (color >> 24) < 255 }, 'expected translucent shading')
      assert(canvas.calls.all? { |call| call.drop(1).all?(Integer) })
    end
    small = ChessRecordingCanvas.new
    ChessPieces.draw(small, black(S::PIECE_KNIGHT), 0, 0, 12)
    assert_operator small.calls.size, :>=, 4
    assert(small.calls.all? { |call| call.drop(1).all?(Integer) })
  end
end

class ChessTest < Minitest::Test
  include ChessVisualTests

  S = ChessState
  KeyStub = Struct.new(:name, :char)
  MouseStub = Struct.new(:kind, :x, :y)
  WindowStub = Struct.new(:cw, :ch)

  # ---- helpers ----

  def setup
    Port.ticks = 0
  end

  def started_chess(players = 2)
    app = Chess.new
    app.start_game(players)
    app
  end

  def white(type) = S::COLOR_WHITE | type
  def black(type) = S::COLOR_BLACK | type

  def board_with(pieces)
    board = Array.new(64, S::EMPTY)
    pieces.each { |square, piece| board[square] = piece }
    board
  end

  def make_state(pieces, turn = S::COLOR_WHITE, castling: 0, en_passant: nil,
                 halfmove_clock: 0, fullmove_number: 1)
    state = S.new.load_position(board_with(pieces), turn, castling, en_passant,
                                halfmove_clock, fullmove_number)
    state.update_status
    state
  end

  def play(state, moves)
    moves.each do |from, to, promo|
      assert state.apply_coordinates(from, to, promo || 0),
             "expected #{from}->#{to} (#{promo}) to be legal"
    end
    state
  end

  def perft(state, depth)
    return 1 if depth == 0

    moves = state.legal_moves
    return moves.size if depth == 1

    nodes = 0
    moves.each do |move|
      saved = state.snapshot
      state.apply_move_unchecked(move)
      nodes += perft(state, depth - 1)
      state.restore(saved)
    end
    nodes
  end

  def move_key(name, char = name) = KeyStub.new(name, char)

  def move_notation(move)
    [move.from, move.to, move.promo, move.capture? ? 1 : 0, move.castling? ? 1 : 0,
     move.en_passant? ? 1 : 0].join(',')
  end

  # ---- initial state and perft ----

  def test_initial_position_fields_and_legal_moves
    state = S.new
    assert_equal S::COLOR_WHITE, state.turn
    assert_equal S::CASTLE_ALL, state.castling
    assert_nil state.en_passant
    assert_equal 0, state.halfmove_clock
    assert_equal 1, state.fullmove_number
    assert_equal S::IN_PLAY, state.status
    assert_equal(16, state.board.count { |piece| S.white_piece?(piece) })
    assert_equal(16, state.board.count { |piece| S.black_piece?(piece) })
    assert_equal 20, state.legal_moves.size
    assert_equal 3_756_939_205, state.state_hash
    assert_equal 0, state.evaluate
    refute state.terminal?
    [0, 2, 3, 5, 7].each do |back_rank_square|
      assert_empty(state.legal_moves.select { |move| move.from == back_rank_square })
    end
  end

  def test_starting_position_perft_from_reference
    state = S.new
    before = state.snapshot
    assert_equal 20, perft(state, 1)
    assert_equal 400, perft(state, 2)
    assert_equal 8_902, perft(state, 3)
    assert_equal before, state.snapshot
  end

  # ---- castling, en passant and promotion ----

  def test_pawn_double_push_and_en_passant_from_reference
    state = play(S.new, [[12, 28], [48, 40], [28, 36], [51, 35]])
    assert_equal 43, state.en_passant
    ep_move = state.legal_moves.find { |move| move.from == 36 && move.to == 43 }
    refute_nil ep_move
    assert ep_move.capture?
    assert ep_move.en_passant?
    assert state.apply_move(ep_move)
    assert_equal S::EMPTY, state.board[35]
    assert_equal white(S::PIECE_PAWN), state.board[43]
    assert_nil state.en_passant
    assert_equal 0, state.halfmove_clock
  end

  def test_en_passant_expires_after_any_other_move
    state = play(S.new, [[12, 28], [51, 35], [1, 18], [48, 40], [28, 36], [57, 42]])
    assert_nil state.en_passant
    refute state.apply_coordinates(36, 43)
    assert state.apply_coordinates(36, 44)
  end

  def test_kingside_and_queenside_castling_from_reference
    state = play(S.new, [[12, 28], [52, 36], [6, 21], [51, 43], [5, 12], [58, 44]])
    castle = state.legal_moves.find { |move| move.from == 4 && move.to == 6 }
    refute_nil castle
    assert castle.castling?
    assert state.apply_move(castle)
    assert_equal S::EMPTY, state.board[4]
    assert_equal white(S::PIECE_KING), state.board[6]
    assert_equal S::EMPTY, state.board[7]
    assert_equal white(S::PIECE_ROOK), state.board[5]
    assert_equal S::CASTLE_ALL ^ 0x03, state.castling

    state = play(state, [[57, 42], [8, 16], [59, 51], [9, 17]])
    castle = state.legal_moves.find { |move| move.from == 60 && move.to == 58 }
    refute_nil castle
    assert castle.castling?
    assert state.apply_move(castle)
    assert_equal S::EMPTY, state.board[60]
    assert_equal black(S::PIECE_KING), state.board[58]
    assert_equal S::EMPTY, state.board[56]
    assert_equal black(S::PIECE_ROOK), state.board[59]
    assert_equal S::CASTLE_ALL ^ 0x0F, state.castling
  end

  def test_castling_rejected_through_out_of_or_into_check
    pieces = { 4 => white(S::PIECE_KING), 56 => black(S::PIECE_KING),
               7 => white(S::PIECE_ROOK), 61 => black(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE, castling: S::CASTLE_WHITE_KINGSIDE)
    refute state.apply_coordinates(4, 6) # f1 is attacked

    pieces = { 4 => white(S::PIECE_KING), 56 => black(S::PIECE_KING),
               7 => white(S::PIECE_ROOK), 60 => black(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE, castling: S::CASTLE_WHITE_KINGSIDE)
    refute state.apply_coordinates(4, 6) # king is in check

    pieces = { 4 => white(S::PIECE_KING), 56 => black(S::PIECE_KING),
               7 => white(S::PIECE_ROOK), 62 => black(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE, castling: S::CASTLE_WHITE_KINGSIDE)
    refute state.apply_coordinates(4, 6) # g1 is attacked
  end

  def test_rook_capture_removes_castling_right
    pieces = { 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
               63 => black(S::PIECE_ROOK), 55 => white(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE, castling: S::CASTLE_ALL)
    assert state.apply_coordinates(55, 63)
    assert_equal S::CASTLE_ALL ^ S::CASTLE_BLACK_KINGSIDE, state.castling
    assert_equal white(S::PIECE_ROOK), state.board[63]
  end

  def test_promotion_offers_all_four_pieces_and_applies_each
    [S::PIECE_QUEEN, S::PIECE_ROOK, S::PIECE_BISHOP, S::PIECE_KNIGHT].each do |promo|
      state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                           48 => white(S::PIECE_PAWN) })
      moves = state.legal_moves.select { |move| move.from == 48 }
      assert_equal [S::PIECE_QUEEN, S::PIECE_ROOK, S::PIECE_BISHOP, S::PIECE_KNIGHT],
                   moves.map(&:promo)
      assert state.apply_coordinates(48, 56, promo)
      assert_equal white(promo), state.board[56]
      assert_equal S::EMPTY, state.board[48]
      assert_equal 0, state.halfmove_clock
      assert_equal S::COLOR_BLACK, state.turn
    end
  end

  def test_capture_promotion_and_black_promotion
    pieces = { 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
               48 => white(S::PIECE_PAWN), 57 => black(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE, halfmove_clock: 4, fullmove_number: 9)
    move = state.legal_moves.find do |candidate|
      candidate.from == 48 && candidate.to == 57 &&
        candidate.promo == S::PIECE_QUEEN
    end
    refute_nil move
    assert move.capture?
    assert state.apply_move(move)
    assert_equal white(S::PIECE_QUEEN), state.board[57]
    assert_equal 0, state.halfmove_clock

    state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                         9 => black(S::PIECE_PAWN) }, S::COLOR_BLACK, halfmove_clock: 3, fullmove_number: 20)
    assert state.apply_coordinates(9, 1, S::PIECE_QUEEN)
    assert_equal black(S::PIECE_QUEEN), state.board[1]
    assert_equal 21, state.fullmove_number
  end

  # ---- check, pins, checkmate, stalemate, 50-move draw ----

  def test_check_detection_and_only_evasion_from_reference
    state = play(S.new, [[12, 28], [52, 36], [3, 39], [57, 42], [39, 53]])
    assert_equal S::CHECK, state.status
    assert state.in_check?(S::COLOR_BLACK)
    legal = state.legal_moves
    assert_equal 1, legal.size
    assert_equal [60, 53], [legal[0].from, legal[0].to]
    assert state.apply_coordinates(60, 53)
    assert_equal S::IN_PLAY, state.status
    refute state.in_check?(S::COLOR_BLACK)
  end

  def test_pinned_piece_cannot_leave_the_pin_line
    pieces = { 4 => white(S::PIECE_KING), 12 => white(S::PIECE_ROOK),
               56 => black(S::PIECE_KING), 60 => black(S::PIECE_ROOK) }
    state = make_state(pieces, S::COLOR_WHITE)
    before = state.snapshot
    refute state.apply_coordinates(12, 21)
    assert_equal before, state.snapshot
    rook_moves = state.legal_moves.select { |move| move.from == 12 }
    assert_equal [20, 28, 36, 44, 52, 60], rook_moves.map(&:to)
    assert(rook_moves.all? { |move| S.square_file(move.to) == 4 })
    assert state.apply_coordinates(12, 20)
  end

  def test_double_check_only_king_moves
    pieces = { 4 => white(S::PIECE_KING), 56 => black(S::PIECE_KING),
               60 => black(S::PIECE_ROOK), 25 => black(S::PIECE_BISHOP) }
    state = make_state(pieces, S::COLOR_WHITE)
    legal = state.legal_moves
    refute_empty legal
    assert(legal.all? { |move| move.from == 4 })
  end

  def test_fools_mate_and_scholars_mate
    state = play(S.new, [[13, 21], [52, 36], [14, 30], [59, 31]])
    assert_equal S::CHECKMATE, state.status
    assert state.terminal?
    assert_empty state.legal_moves
    assert_nil ChessSearch.select_ai_move(state, 2)

    state = play(S.new, [[12, 28], [52, 36], [5, 26], [57, 42], [3, 39], [62, 45], [39, 53]])
    assert_equal S::CHECKMATE, state.status
    assert_equal 999_999, state.evaluate
  end

  def test_stalemate_is_a_draw_and_has_no_moves
    state = make_state({ 53 => white(S::PIECE_KING), 46 => white(S::PIECE_QUEEN),
                         63 => black(S::PIECE_KING) }, S::COLOR_BLACK)
    assert_equal S::STALEMATE, state.status
    assert state.terminal?
    refute state.in_check?(S::COLOR_BLACK)
    assert_empty state.legal_moves
    assert_equal 0, state.evaluate
    assert_nil ChessSearch.select_ai_move(state, 2)
  end

  def test_fifty_move_draw_after_quiet_move_and_checkmate_priority
    state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING) },
                       S::COLOR_WHITE, halfmove_clock: 99, fullmove_number: 50)
    assert state.apply_coordinates(4, 12)
    assert_equal 100, state.halfmove_clock
    assert_equal S::DRAW_50_MOVE, state.status
    assert state.terminal?
    assert_equal 0, state.evaluate

    pawn_push = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                             12 => white(S::PIECE_PAWN) }, S::COLOR_WHITE, halfmove_clock: 99, fullmove_number: 50)
    assert pawn_push.apply_coordinates(12, 20)
    assert_equal 0, pawn_push.halfmove_clock
    assert_equal S::IN_PLAY, pawn_push.status

    mate = make_state({ 45 => white(S::PIECE_KING), 54 => white(S::PIECE_QUEEN),
                        63 => black(S::PIECE_KING) }, S::COLOR_BLACK, halfmove_clock: 100, fullmove_number: 60)
    assert_equal S::CHECKMATE, mate.status
    assert_equal 999_999, mate.evaluate
  end

  # ---- rejections and state restore ----

  def test_illegal_moves_are_rejected_without_mutation
    state = play(S.new, [[12, 28], [52, 36]])
    before = state.snapshot
    refute state.apply_coordinates(12, 20)
    refute state.apply_coordinates(57, 42) # wrong side
    refute state.apply_coordinates(28, 37) # pawn cannot capture empty square
    refute state.apply_coordinates(-1, 8)
    refute state.apply_coordinates(0, 99)
    refute state.apply_coordinates(48, 56, S::PIECE_QUEEN) # no pawn there
    assert_equal before, state.snapshot
    assert_equal S::IN_PLAY, state.status
  end

  def test_missing_promotion_piece_is_rejected
    state = make_state({ 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
                         48 => white(S::PIECE_PAWN) })
    before = state.snapshot
    refute state.apply_coordinates(48, 56, 0)
    assert_equal before, state.snapshot
  end

  def test_apply_move_uses_caller_flags_like_reference
    state = play(S.new, [[12, 28], [51, 35], [28, 35]])
    before = state.snapshot
    raw = ChessMove.new(59, 35) # capture flag absent
    assert state.apply_move(raw)
    refute_equal before, state.snapshot
    assert_equal black(S::PIECE_QUEEN), state.board[35]
    assert_equal 1, state.halfmove_clock # reference trusts the flag for captures
  end

  def test_snapshot_restore_explore_and_search_preserve_every_field
    state = play(S.new, [[12, 28], [52, 36], [6, 21]])
    before = state.snapshot
    move = state.legal_moves.first
    saved = state.snapshot
    state.apply_move_unchecked(move)
    refute_equal saved, state.snapshot
    state.restore(saved)
    assert_equal saved, state.snapshot

    choice = ChessSearch.select_ai_move(state, 2)
    refute_nil choice
    assert_equal before, state.snapshot
    assert(state.legal_moves.any? { |legal| legal.same_squares?(choice) })
  end

  # ---- search and evaluation ----

  def test_incremental_search_session_matches_reference_choice
    state = S.new
    expected = ChessSearch.select_ai_move(state, 2)
    session = ChessSearchSession.new(state, 2)
    steps = 0
    until session.done?
      assert session.step
      steps += 1
    end
    assert_operator steps, :>, 1
    assert expected.same_move?(session.best_move)
    assert_equal '1,18,0,0,0,0', move_notation(session.best_move)
  end

  def test_search_is_deterministic_and_matches_reference_fixture
    expected = ChessMove.new(1, 18)
    assert expected.same_move?(ChessSearch.select_ai_move(S.new, 2))
    assert expected.same_move?(ChessSearch.select_ai_move(S.new, 2))
    assert expected.same_move?(ChessSearch.select_ai_move(S.new, 1))
    assert expected.same_move?(ChessSearch.select_ai_move(S.new, 0)) # depth 0 means depth 1

    state = play(S.new, [[12, 28], [52, 36]])
    assert ChessMove.new(1, 18).same_move?(ChessSearch.select_ai_move(state, 2))
    expected_state = state.copy
    assert expected_state.apply_move(ChessMove.new(1, 18))
    refute_equal state.snapshot, expected_state.snapshot
  end

  # ---- app wiring ----

  def test_app_keyboard_move_mode_new_game_and_button_focus
    app = started_chess
    assert_equal Chess::MODE_TWO_PLAYERS, app.mode
    assert_equal 20, app.state.legal_moves.size
    assert_equal 12, app.cursor

    app.key(move_key('enter')) # select e2
    assert_equal 12, app.selected
    app.key(move_key('up'))
    assert_equal 20, app.cursor # e3
    app.key(move_key('enter')) # move e2 -> e3
    assert_equal 0, app.state.board[12]
    assert_equal white(S::PIECE_PAWN), app.state.board[20]
    assert_equal S::COLOR_BLACK, app.state.turn

    app.key(move_key('m'))
    assert_equal Chess::MODE_COMPUTER, app.mode
    app.key(move_key('m'))
    assert_equal Chess::MODE_TWO_PLAYERS, app.mode

    app.key(move_key('n'))
    assert_equal S::COLOR_WHITE, app.state.turn
    assert_equal 20, app.state.legal_moves.size

    app.key(move_key('tab'))
    assert_equal Chess::FOCUS_NEW_GAME, app.instance_variable_get(:@focus)
    app.key(move_key('enter'))
    assert_equal 20, app.state.legal_moves.size
  end

  def test_app_promotion_chooser_and_escape
    pieces = { 4 => white(S::PIECE_KING), 60 => black(S::PIECE_KING),
               48 => white(S::PIECE_PAWN) }
    app = started_chess
    app.instance_variable_set(:@state, make_state(pieces))
    app.refresh_legal_moves
    app.click_square(48)
    app.click_square(56)
    assert app.promotion_open?
    assert_equal [S::PIECE_QUEEN, S::PIECE_ROOK, S::PIECE_BISHOP, S::PIECE_KNIGHT],
                 app.promo_moves.map(&:promo)
    app.key(move_key('right'))
    assert_equal 1, app.promo_index
    app.key(move_key('enter'))
    refute app.promotion_open?
    assert_equal white(S::PIECE_ROOK), app.state.board[56]
    assert_equal S::COLOR_BLACK, app.state.turn

    app.instance_variable_set(:@state, make_state(pieces))
    app.refresh_legal_moves
    app.click_square(48)
    app.click_square(56)
    app.key(move_key('n', 'n')) # knight, not New Game
    refute app.promotion_open?
    assert_equal white(S::PIECE_KNIGHT), app.state.board[56]
    assert_equal S::COLOR_BLACK, app.state.turn

    app.instance_variable_set(:@state, make_state(pieces))
    app.refresh_legal_moves
    app.click_square(48)
    app.click_square(56)
    app.key(move_key('esc'))
    refute app.promotion_open?
    assert_nil app.selected
    assert_equal white(S::PIECE_PAWN), app.state.board[48]
  end

  def test_app_computer_turn_is_incremental_blocks_human_and_matches_search
    app = started_chess
    app.click_square(12)
    app.click_square(28)
    expected_state = app.state.copy
    expected_move = ChessSearch.select_ai_move(expected_state, Chess::AI_DEPTH)
    assert expected_state.apply_move(expected_move)

    app.toggle_mode
    assert_equal Chess::MODE_COMPUTER, app.mode
    assert app.thinking?
    before = app.state.snapshot
    app.click_square(52)
    app.key(move_key('enter'))
    assert_equal before, app.state.snapshot

    steps = 0
    while app.thinking? && steps < 200
      app.tick
      steps += 1
    end
    refute app.thinking?
    assert_operator steps, :>, 1
    assert_operator steps, :<=, 64
    assert_equal S::COLOR_WHITE, app.state.turn
    assert_equal expected_state.snapshot, app.state.snapshot
    assert app.human_can_act?
  end

  def test_app_cancels_pending_computer_work_on_new_game_and_close
    app = started_chess
    app.click_square(12)
    app.click_square(28)
    app.toggle_mode
    assert app.thinking?
    app.new_game
    refute app.thinking?
    assert_equal S::COLOR_WHITE, app.state.turn
    assert_equal 20, app.state.legal_moves.size
    before = app.state.snapshot
    app.tick
    assert_equal before, app.state.snapshot

    app.click_square(12)
    app.click_square(28)
    assert app.thinking? # mode stayed vs Computer after New Game
    before = app.state.snapshot
    app.closed
    refute app.thinking?
    app.tick
    assert_equal before, app.state.snapshot
  end

  def test_app_toggling_back_to_two_players_cancels_search
    app = started_chess
    app.click_square(12)
    app.click_square(28)
    app.toggle_mode
    assert app.thinking?
    app.toggle_mode
    assert_equal Chess::MODE_TWO_PLAYERS, app.mode
    refute app.thinking?
    before = app.state.snapshot
    app.tick
    assert_equal before, app.state.snapshot
    app.click_square(52)
    app.click_square(36)
    assert_equal S::COLOR_WHITE, app.state.turn
  end

  def test_app_hover_clears_and_minimum_geometry_fits
    app = started_chess
    app.window = WindowStub.new(200, 120)
    assert app.compact?
    assert_operator app.cell_size, :>=, 1
    assert_operator app.board_px, :<=, 200
    assert_operator app.board_top + app.board_px, :<=, 120
    assert_operator app.button_rect(1)[0] + app.button_rect(1)[2], :<=, 200

    center_x = app.square_x(12) + (app.cell_size / 2)
    center_y = app.square_y(12) + (app.cell_size / 2)
    app.mouse(MouseStub.new('move', center_x, center_y))
    assert_equal 12, app.instance_variable_get(:@hot_cell)
    app.mouse(MouseStub.new('move', -1, -1))
    assert_equal(-1, app.instance_variable_get(:@hot_cell))
    app.mouse(MouseStub.new('move', center_x, center_y))
    assert_equal 12, app.instance_variable_get(:@hot_cell)
    app.mouse(MouseStub.new('leave', 0, 0))
    assert_equal(-1, app.instance_variable_get(:@hot_cell))
  end

  def test_app_opens_start_screen_and_both_modes_start_fresh
    app = Chess.new
    assert app.start_open?
    assert_equal Chess::MODE_TWO_PLAYERS, app.mode

    app.key(move_key('1', '1'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    assert_equal Chess::MODE_COMPUTER, app.mode
    assert_equal S::COLOR_WHITE, app.state.turn
    assert_equal 20, app.state.legal_moves.size

    two = Chess.new
    rect = two.instance_variable_get(:@start).button_rect(1)
    two.mouse(MouseStub.new('down', rect[0] + (rect[2] / 2), rect[1] + (rect[3] / 2)))
    Port.ticks += StartScreen::FADE_OUT_TICKS
    two.tick
    refute two.start_open?
    assert_equal Chess::MODE_TWO_PLAYERS, two.mode
  end
end
