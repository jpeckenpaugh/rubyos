# Chess: a local two-player game or a modest computer opponent.
#
# The rule machine and alpha-beta search below are ported from ldlt-chess 0.1.3
# (crate ldlt-chess) in jpeckenpaugh/ldlt-games at commit
# b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-chess
# Copyright (c) 2026 Jarad Peckenpaugh. MIT License:
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions: The above copyright
# notice and this permission notice shall be included in all copies or
# substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS",
# WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
# TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
# FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
# TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR
# THE USE OR OTHER DEALINGS IN THE SOFTWARE.
#
# The rules classes (ChessMove, ChessState, ChessEvaluator, ChessSearch and
# ChessSearchSession) own the board, legal moves, transitions, outcomes and
# search. They know nothing about drawing, input or the clock. The App below
# only presents them, and runs one bounded search step per tick.

require_relative '../lib/start_screen'

# One chess move. Promotions carry a piece type; castling and en passant are
# flagged just as in the Rust reference.
class ChessMove
  attr_reader :from, :to, :promo

  def initialize(from, to, promo = 0, capture: false, castling: false, en_passant: false)
    @from = from
    @to = to
    @promo = promo
    @capture = capture
    @castling = castling
    @en_passant = en_passant
  end

  def capture? = @capture
  def castling? = @castling
  def en_passant? = @en_passant

  # The reference compares from/to/promo when accepting a move.
  def same_squares?(other)
    @from == other.from && @to == other.to && @promo == other.promo
  end

  def same_move?(other)
    same_squares?(other) && capture? == other.capture? &&
      castling? == other.castling? && en_passant? == other.en_passant?
  end

  def to_a = [@from, @to, @promo, @capture, @castling, @en_passant]
end

# The pure chess state machine: an 8x8 board, side to move, castling rights,
# en passant square, the two move counters, status, legal move generation and
# move application. Squares are 0..63 row by row with rank 0 (White's back
# rank) first, matching the reference.
class ChessState
  EMPTY = 0
  COLOR_WHITE = 0x08
  COLOR_BLACK = 0x10
  PIECE_PAWN = 1
  PIECE_KNIGHT = 2
  PIECE_BISHOP = 3
  PIECE_ROOK = 4
  PIECE_QUEEN = 5
  PIECE_KING = 6

  CASTLE_WHITE_KINGSIDE = 0x01
  CASTLE_WHITE_QUEENSIDE = 0x02
  CASTLE_BLACK_KINGSIDE = 0x04
  CASTLE_BLACK_QUEENSIDE = 0x08
  CASTLE_ALL = 0x0F

  BOARD_SQUARES = 64
  MAX_LEGAL_MOVES = 128

  IN_PLAY = 0
  CHECK = 1
  CHECKMATE = 2
  STALEMATE = 3
  DRAW_50_MOVE = 4
  STATUS_NAMES = %w[in_play check checkmate stalemate draw_50_move].freeze

  PIECE_LETTERS = ['', 'P', 'N', 'B', 'R', 'Q', 'K'].freeze
  PROMOTION_TYPES = [PIECE_QUEEN, PIECE_ROOK, PIECE_BISHOP, PIECE_KNIGHT].freeze

  KNIGHT_DELTAS = [[-2, -1], [-2, 1], [-1, -2], [-1, 2],
                   [1, -2], [1, 2], [2, -1], [2, 1]].freeze
  KING_DELTAS = [[-1, -1], [-1, 0], [-1, 1], [0, -1],
                 [0, 1], [1, -1], [1, 0], [1, 1]].freeze
  ORTHO_DIRS = [[-1, 0], [1, 0], [0, -1], [0, 1]].freeze
  DIAG_DIRS = [[-1, -1], [-1, 1], [1, -1], [1, 1]].freeze

  attr_reader :board, :turn, :castling, :en_passant, :halfmove_clock, :fullmove_number, :status

  def self.piece_color(piece) = piece & (COLOR_WHITE | COLOR_BLACK)
  def self.piece_type(piece) = piece & 0x07
  def self.white_piece?(piece) = (piece & COLOR_WHITE) != 0
  def self.black_piece?(piece) = (piece & COLOR_BLACK) != 0
  def self.piece?(piece) = (piece & 0x07) != 0
  def self.opponent_color(color) = color == COLOR_WHITE ? COLOR_BLACK : COLOR_WHITE
  def self.square_file(square) = square & 7
  def self.square_rank(square) = square >> 3
  def self.letter_for(piece_type) = PIECE_LETTERS[piece_type]

  def self.in_bounds?(file, rank)
    file.between?(0, 7) && rank >= 0 && rank <= 7
  end

  def self.coord_to_square(file, rank)
    in_bounds?(file, rank) ? (rank * 8) + file : nil
  end

  def initialize
    @board = Array.new(BOARD_SQUARES, EMPTY)
    setup_start_position
    @turn = COLOR_WHITE
    @castling = CASTLE_ALL
    @en_passant = nil
    @halfmove_clock = 0
    @fullmove_number = 1
    @status = IN_PLAY
  end

  # Replaces every explicit field, for regression fixtures and copying.
  def load_position(board, turn, castling, en_passant, halfmove_clock, fullmove_number,
                    status = IN_PLAY)
    @board = board.dup
    @turn = turn
    @castling = castling
    @en_passant = en_passant
    @halfmove_clock = halfmove_clock
    @fullmove_number = fullmove_number
    @status = status
    self
  end

  def snapshot
    [@board.dup, @turn, @castling, @en_passant, @halfmove_clock, @fullmove_number, @status]
  end

  def restore(saved)
    @board = saved[0].dup
    @turn = saved[1]
    @castling = saved[2]
    @en_passant = saved[3]
    @halfmove_clock = saved[4]
    @fullmove_number = saved[5]
    @status = saved[6]
    self
  end

  def copy
    ChessState.new.load_position(@board, @turn, @castling, @en_passant,
                                 @halfmove_clock, @fullmove_number, @status)
  end

  def terminal? = @status == CHECKMATE || @status == STALEMATE || @status == DRAW_50_MOVE

  # FNV-1a 32-bit state hash, wrapping like Rust's u32 arithmetic.
  def state_hash
    hash = 2_166_136_261
    square = 0
    while square < BOARD_SQUARES
      hash ^= @board[square]
      hash = (hash * 16_777_619) & 0xFFFFFFFF
      square += 1
    end
    hash ^= @turn
    hash = (hash * 16_777_619) & 0xFFFFFFFF
    hash ^= @castling
    hash = (hash * 16_777_619) & 0xFFFFFFFF
    ep_byte = @en_passant.nil? ? 0xFF : @en_passant
    hash ^= ep_byte
    (hash * 16_777_619) & 0xFFFFFFFF
  end

  def find_king(color)
    king = color | PIECE_KING
    square = 0
    while square < BOARD_SQUARES
      return square if @board[square] == king

      square += 1
    end
    nil
  end

  # True when any piece of attacker_color attacks square.
  def square_attacked?(square, attacker_color)
    file = square & 7
    rank = square >> 3
    attacked_by_pawn?(file, rank, attacker_color) ||
      attacked_by_knight?(file, rank, attacker_color) ||
      attacked_by_king?(file, rank, attacker_color) ||
      attacked_on_rays?(file, rank, attacker_color)
  end

  def in_check?(color)
    king_square = find_king(color)
    return false if king_square.nil?

    square_attacked?(king_square, ChessState.opponent_color(color))
  end

  # Pseudo-legal moves for the side to move, in the reference's exact order.
  def generate_pseudo_legal_moves
    moves = []
    square = 0
    while square < BOARD_SQUARES
      piece = @board[square]
      if piece != EMPTY && ChessState.piece_color(piece) == @turn
        case ChessState.piece_type(piece)
        when PIECE_PAWN then generate_pawn_moves(moves, square)
        when PIECE_KNIGHT then generate_knight_moves(moves, square)
        when PIECE_BISHOP, PIECE_ROOK, PIECE_QUEEN
          generate_slider_moves(moves, square, piece)
        when PIECE_KING then generate_king_moves(moves, square)
        end
      end
      square += 1
    end
    moves
  end

  # Applies a move without legality checks, exactly as the reference does.
  def apply_move_unchecked(move)
    piece = @board[move.from]
    piece_kind = ChessState.piece_type(piece)
    mover = @turn

    @en_passant = nil
    update_move_counters(piece_kind, move, mover)

    if move.castling?
      apply_castling(move, piece)
    elsif move.en_passant?
      apply_en_passant(move, piece, mover)
    else
      apply_normal_move(move, piece, piece_kind, mover)
    end

    update_castling_rights(move)
    @turn = ChessState.opponent_color(mover)
  end

  # All strictly legal moves for the active side.
  def legal_moves
    pseudo = generate_pseudo_legal_moves
    legal = []
    mover = @turn
    index = 0
    while index < pseudo.size && legal.size < MAX_LEGAL_MOVES
      move = pseudo[index]
      saved = snapshot
      apply_move_unchecked(move)
      legal << move unless in_check?(mover)
      restore(saved)
      index += 1
    end
    legal
  end

  def update_status
    moves = legal_moves
    checked = in_check?(@turn)
    @status = if moves.empty?
                checked ? CHECKMATE : STALEMATE
              elsif @halfmove_clock >= 100
                DRAW_50_MOVE
              elsif checked
                CHECK
              else
                IN_PLAY
              end
  end

  # Applies a legal move; answers self, or false leaving the state untouched.
  def apply_move(move)
    legal = legal_moves
    found = false
    index = 0
    while index < legal.size
      if legal[index].same_squares?(move)
        found = true
        break
      end
      index += 1
    end
    return false unless found

    apply_move_unchecked(move)
    update_status
    self
  end

  # Applies the canonical legal move for from/to/promo; returns true or false.
  def apply_coordinates(from, to, promo = 0)
    legal = legal_moves
    index = 0
    while index < legal.size
      move = legal[index]
      return apply_move(move) if move.from == from && move.to == to && move.promo == promo

      index += 1
    end
    false
  end

  def evaluate = ChessEvaluator.evaluate(self)

  private

  def setup_start_position
    back = [PIECE_ROOK, PIECE_KNIGHT, PIECE_BISHOP, PIECE_QUEEN,
            PIECE_KING, PIECE_BISHOP, PIECE_KNIGHT, PIECE_ROOK]
    file = 0
    while file < 8
      @board[file] = COLOR_WHITE | back[file]
      @board[8 + file] = COLOR_WHITE | PIECE_PAWN
      @board[48 + file] = COLOR_BLACK | PIECE_PAWN
      @board[56 + file] = COLOR_BLACK | back[file]
      file += 1
    end
  end

  def attacked_by_pawn?(file, rank, attacker_color)
    pawn = attacker_color | PIECE_PAWN
    pawn_rank = attacker_color == COLOR_WHITE ? rank - 1 : rank + 1
    return false unless ChessState.in_bounds?(0, pawn_rank)

    return true if file > 0 && @board[(pawn_rank * 8) + file - 1] == pawn

    file < 7 && @board[(pawn_rank * 8) + file + 1] == pawn
  end

  def attacked_by_knight?(file, rank, attacker_color)
    knight = attacker_color | PIECE_KNIGHT
    index = 0
    while index < KNIGHT_DELTAS.size
      delta = KNIGHT_DELTAS[index]
      nf = file + delta[0]
      nr = rank + delta[1]
      return true if ChessState.in_bounds?(nf, nr) && @board[(nr * 8) + nf] == knight

      index += 1
    end
    false
  end

  def attacked_by_king?(file, rank, attacker_color)
    king = attacker_color | PIECE_KING
    index = 0
    while index < KING_DELTAS.size
      delta = KING_DELTAS[index]
      kf = file + delta[0]
      kr = rank + delta[1]
      return true if ChessState.in_bounds?(kf, kr) && @board[(kr * 8) + kf] == king

      index += 1
    end
    false
  end

  def attacked_on_rays?(file, rank, attacker_color)
    rook = attacker_color | PIECE_ROOK
    bishop = attacker_color | PIECE_BISHOP
    queen = attacker_color | PIECE_QUEEN
    ray_attacked?(file, rank, ORTHO_DIRS, rook, queen) ||
      ray_attacked?(file, rank, DIAG_DIRS, bishop, queen)
  end

  def ray_attacked?(file, rank, directions, slider, queen)
    index = 0
    while index < directions.size
      direction = directions[index]
      step = 1
      loop do
        nf = file + (direction[0] * step)
        nr = rank + (direction[1] * step)
        break unless ChessState.in_bounds?(nf, nr)

        piece = @board[(nr * 8) + nf]
        if piece != EMPTY
          return true if piece == slider || piece == queen

          break
        end
        step += 1
      end
      index += 1
    end
    false
  end

  def push_move(moves, move)
    moves << move if moves.size < MAX_LEGAL_MOVES
    nil
  end

  def push_promotions(moves, from, to, capture)
    index = 0
    while index < PROMOTION_TYPES.size
      push_move(moves, ChessMove.new(from, to, PROMOTION_TYPES[index], capture: capture))
      index += 1
    end
  end

  def generate_pawn_moves(moves, square)
    file = square & 7
    rank = square >> 3
    if @turn == COLOR_WHITE
      forward_rank = rank + 1
      start_rank = 1
      promo_rank = 7
    else
      forward_rank = rank - 1
      start_rank = 6
      promo_rank = 0
    end

    return unless ChessState.in_bounds?(0, forward_rank)

    forward = (forward_rank * 8) + file
    generate_pawn_push(moves, square, file, rank, forward, forward_rank, start_rank, promo_rank)
    generate_pawn_captures(moves, square, file, forward_rank, promo_rank)
  end

  def generate_pawn_push(moves, square, file, rank, forward, forward_rank, start_rank, promo_rank)
    return unless @board[forward] == EMPTY

    if forward_rank == promo_rank
      push_promotions(moves, square, forward, false)
      return
    end
    push_move(moves, ChessMove.new(square, forward))
    return unless rank == start_rank

    double_rank = @turn == COLOR_WHITE ? rank + 2 : rank - 2
    double_square = (double_rank * 8) + file
    push_move(moves, ChessMove.new(square, double_square)) if @board[double_square] == EMPTY
  end

  def generate_pawn_captures(moves, square, file, forward_rank, promo_rank)
    offset = -1
    while offset <= 1
      capture_file = file + offset
      if capture_file.between?(0, 7)
        target_square = (forward_rank * 8) + capture_file
        generate_pawn_capture(moves, square, target_square, forward_rank, promo_rank)
      end
      offset += 2
    end
  end

  def generate_pawn_capture(moves, square, target_square, forward_rank, promo_rank)
    target = @board[target_square]
    if target != EMPTY && ChessState.piece_color(target) != @turn
      if forward_rank == promo_rank
        push_promotions(moves, square, target_square, true)
      else
        push_move(moves, ChessMove.new(square, target_square, 0, capture: true))
      end
    elsif @en_passant == target_square
      push_move(moves, ChessMove.new(square, target_square, 0, capture: true, en_passant: true))
    end
  end

  def generate_knight_moves(moves, square)
    file = square & 7
    rank = square >> 3
    index = 0
    while index < KNIGHT_DELTAS.size
      delta = KNIGHT_DELTAS[index]
      dest = ChessState.coord_to_square(file + delta[0], rank + delta[1])
      add_leaper_move(moves, square, dest) unless dest.nil?
      index += 1
    end
  end

  def add_leaper_move(moves, from, dest)
    target = @board[dest]
    if target == EMPTY
      push_move(moves, ChessMove.new(from, dest))
    elsif ChessState.piece_color(target) != @turn
      push_move(moves, ChessMove.new(from, dest, 0, capture: true))
    end
  end

  def generate_slider_moves(moves, square, piece)
    kind = ChessState.piece_type(piece)
    generate_rays(moves, square, ORTHO_DIRS) if [PIECE_ROOK, PIECE_QUEEN].include?(kind)
    generate_rays(moves, square, DIAG_DIRS) if [PIECE_BISHOP, PIECE_QUEEN].include?(kind)
  end

  def generate_rays(moves, square, directions)
    file = square & 7
    rank = square >> 3
    index = 0
    while index < directions.size
      direction = directions[index]
      step = 1
      loop do
        nf = file + (direction[0] * step)
        nr = rank + (direction[1] * step)
        break unless ChessState.in_bounds?(nf, nr)

        dest = (nr * 8) + nf
        target = @board[dest]
        if target == EMPTY
          push_move(moves, ChessMove.new(square, dest))
        else
          if ChessState.piece_color(target) == ChessState.opponent_color(@turn)
            push_move(moves, ChessMove.new(square, dest, 0, capture: true))
          end
          break
        end
        step += 1
      end
      index += 1
    end
  end

  def generate_king_moves(moves, square)
    file = square & 7
    rank = square >> 3
    index = 0
    while index < KING_DELTAS.size
      delta = KING_DELTAS[index]
      dest = ChessState.coord_to_square(file + delta[0], rank + delta[1])
      add_leaper_move(moves, square, dest) unless dest.nil?
      index += 1
    end
    generate_castling(moves, square)
  end

  def generate_castling(moves, square)
    if @turn == COLOR_WHITE && square == 4
      generate_white_castling(moves)
    elsif @turn == COLOR_BLACK && square == 60
      generate_black_castling(moves)
    end
  end

  def generate_white_castling(moves)
    white_rook = COLOR_WHITE | PIECE_ROOK
    if (@castling & CASTLE_WHITE_KINGSIDE) != 0 && empty_squares?(5, 6) &&
       @board[7] == white_rook && !square_attacked?(4, COLOR_BLACK) &&
       !square_attacked?(5, COLOR_BLACK) && !square_attacked?(6, COLOR_BLACK)
      push_move(moves, ChessMove.new(4, 6, 0, castling: true))
    end
    return unless (@castling & CASTLE_WHITE_QUEENSIDE) != 0
    return unless empty_squares?(1, 2, 3) && @board[0] == white_rook
    return if square_attacked?(4, COLOR_BLACK) || square_attacked?(3, COLOR_BLACK) ||
              square_attacked?(2, COLOR_BLACK)

    push_move(moves, ChessMove.new(4, 2, 0, castling: true))
  end

  def generate_black_castling(moves)
    black_rook = COLOR_BLACK | PIECE_ROOK
    if (@castling & CASTLE_BLACK_KINGSIDE) != 0 && empty_squares?(61, 62) &&
       @board[63] == black_rook && !square_attacked?(60, COLOR_WHITE) &&
       !square_attacked?(61, COLOR_WHITE) && !square_attacked?(62, COLOR_WHITE)
      push_move(moves, ChessMove.new(60, 62, 0, castling: true))
    end
    return unless (@castling & CASTLE_BLACK_QUEENSIDE) != 0
    return unless empty_squares?(57, 58, 59) && @board[56] == black_rook
    return if square_attacked?(60, COLOR_WHITE) || square_attacked?(59, COLOR_WHITE) ||
              square_attacked?(58, COLOR_WHITE)

    push_move(moves, ChessMove.new(60, 58, 0, castling: true))
  end

  def empty_squares?(first, second, third = nil)
    empty = @board[first] == EMPTY && @board[second] == EMPTY
    empty &&= @board[third] == EMPTY unless third.nil?
    empty
  end

  def update_move_counters(piece_kind, move, mover)
    if piece_kind == PIECE_PAWN || move.capture?
      @halfmove_clock = 0
    elsif @halfmove_clock < 0xFFFF
      @halfmove_clock += 1
    end
    @fullmove_number += 1 if mover == COLOR_BLACK && @fullmove_number < 0xFFFF
  end

  def apply_castling(move, piece)
    @board[move.from] = EMPTY
    @board[move.to] = piece
    case move.to
    when 6
      @board[7] = EMPTY
      @board[5] = COLOR_WHITE | PIECE_ROOK
    when 2
      @board[0] = EMPTY
      @board[3] = COLOR_WHITE | PIECE_ROOK
    when 62
      @board[63] = EMPTY
      @board[61] = COLOR_BLACK | PIECE_ROOK
    when 58
      @board[56] = EMPTY
      @board[59] = COLOR_BLACK | PIECE_ROOK
    end
  end

  def apply_en_passant(move, piece, mover)
    @board[move.from] = EMPTY
    @board[move.to] = piece
    captured = mover == COLOR_WHITE ? move.to - 8 : move.to + 8
    @board[captured] = EMPTY
  end

  def apply_normal_move(move, piece, piece_kind, mover)
    @board[move.from] = EMPTY
    @board[move.to] = if move.promo == 0
                        piece
                      else
                        mover | move.promo
                      end
    return unless piece_kind == PIECE_PAWN

    from_rank = move.from >> 3
    to_rank = move.to >> 3
    return unless (to_rank - from_rank).abs == 2

    @en_passant = (((from_rank + to_rank) / 2) * 8) + (move.from & 7)
  end

  def update_castling_rights(move)
    @castling &= CASTLE_ALL ^ (CASTLE_WHITE_KINGSIDE | CASTLE_WHITE_QUEENSIDE) if move.from == 4 || move.to == 4
    @castling &= CASTLE_ALL ^ (CASTLE_BLACK_KINGSIDE | CASTLE_BLACK_QUEENSIDE) if move.from == 60 || move.to == 60
    @castling &= CASTLE_ALL ^ CASTLE_WHITE_QUEENSIDE if move.from == 0 || move.to == 0
    @castling &= CASTLE_ALL ^ CASTLE_WHITE_KINGSIDE if move.from == 7 || move.to == 7
    @castling &= CASTLE_ALL ^ CASTLE_BLACK_QUEENSIDE if move.from == 56 || move.to == 56
    @castling &= CASTLE_ALL ^ CASTLE_BLACK_KINGSIDE if move.from == 63 || move.to == 63
  end
end

# Static evaluation: material plus the reference's piece-square tables.
module ChessEvaluator
  PAWN_TABLE = [
    0, 0, 0, 0, 0, 0, 0, 0,
    5, 10, 10, -20, -20, 10, 10, 5,
    5, -5, -10, 0, 0, -10, -5, 5,
    0, 0, 0, 20, 20, 0, 0, 0,
    5, 5, 10, 25, 25, 10, 5, 5,
    10, 10, 20, 30, 30, 20, 10, 10,
    50, 50, 50, 50, 50, 50, 50, 50,
    0, 0, 0, 0, 0, 0, 0, 0
  ].freeze
  KNIGHT_TABLE = [
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0, 5, 5, 0, -20, -40,
    -30, 5, 10, 15, 15, 10, 5, -30,
    -30, 0, 15, 20, 20, 15, 0, -30,
    -30, 5, 15, 20, 20, 15, 5, -30,
    -30, 0, 10, 15, 15, 10, 0, -30,
    -40, -20, 0, 0, 0, 0, -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50
  ].freeze
  BISHOP_TABLE = [
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 5, 0, 0, 0, 0, 5, -10,
    -10, 10, 10, 10, 10, 10, 10, -10,
    -10, 0, 10, 10, 10, 10, 0, -10,
    -10, 5, 5, 10, 10, 5, 5, -10,
    -10, 0, 5, 10, 10, 5, 0, -10,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -20, -10, -10, -10, -10, -10, -10, -20
  ].freeze
  ROOK_TABLE = [
    0, 0, 0, 5, 5, 0, 0, 0,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    5, 10, 10, 10, 10, 10, 10, 5,
    0, 0, 0, 0, 0, 0, 0, 0
  ].freeze
  QUEEN_TABLE = [
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0, 5, 0, 0, 0, 0, -10,
    -10, 5, 5, 5, 5, 5, 0, -10,
    0, 0, 5, 5, 5, 5, 0, -5,
    -5, 0, 5, 5, 5, 5, 0, -5,
    -10, 0, 5, 5, 5, 5, 0, -10,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -20, -10, -10, -5, -5, -10, -10, -20
  ].freeze
  KING_TABLE = [
    20, 30, 10, 0, 0, 10, 30, 20,
    20, 20, 0, 0, 0, 0, 20, 20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30
  ].freeze

  def self.evaluate(state)
    if state.status == ChessState::CHECKMATE
      return state.turn == ChessState::COLOR_WHITE ? -999_999 : 999_999
    end
    return 0 if [ChessState::STALEMATE, ChessState::DRAW_50_MOVE].include?(state.status)

    score = 0
    square = 0
    while square < ChessState::BOARD_SQUARES
      piece = state.board[square]
      if piece != ChessState::EMPTY
        piece_type = ChessState.piece_type(piece)
        white = ChessState.white_piece?(piece)
        placed_square = white ? square : 63 - square
        piece_score = material(piece_type) + placement(piece_type, placed_square)
        score += white ? piece_score : -piece_score
      end
      square += 1
    end
    score
  end

  def self.material(piece_type)
    case piece_type
    when ChessState::PIECE_PAWN then 100
    when ChessState::PIECE_KNIGHT then 320
    when ChessState::PIECE_BISHOP then 330
    when ChessState::PIECE_ROOK then 500
    when ChessState::PIECE_QUEEN then 900
    when ChessState::PIECE_KING then 20_000
    else 0
    end
  end

  def self.placement(piece_type, square)
    case piece_type
    when ChessState::PIECE_PAWN then PAWN_TABLE[square]
    when ChessState::PIECE_KNIGHT then KNIGHT_TABLE[square]
    when ChessState::PIECE_BISHOP then BISHOP_TABLE[square]
    when ChessState::PIECE_ROOK then ROOK_TABLE[square]
    when ChessState::PIECE_QUEEN then QUEEN_TABLE[square]
    when ChessState::PIECE_KING then KING_TABLE[square]
    else 0
    end
  end
end

# Alpha-beta minimax, matching the reference's move order, bounds, mate
# scores and strict tie-breaking (the first legal move wins a tie).
module ChessSearch
  LOW_BOUND = -10_000_000
  HIGH_BOUND = 10_000_000

  def self.select_ai_move(state, depth)
    session = ChessSearchSession.new(state, depth)
    session.step until session.done?
    session.best_move
  end

  def self.minimax(state, depth, alpha, beta, maximizing)
    moves = state.legal_moves
    if moves.empty?
      return 0 unless state.in_check?(state.turn)

      return maximizing ? -900_000 - (depth * 1000) : 900_000 + (depth * 1000)
    end
    return state.evaluate if depth == 0 || state.halfmove_clock >= 100

    if maximizing
      maximize(state, moves, depth, alpha, beta)
    else
      minimize(state, moves, depth, alpha, beta)
    end
  end

  def self.maximize(state, moves, depth, alpha, beta)
    best = LOW_BOUND
    current_alpha = alpha
    index = 0
    while index < moves.size
      saved = state.snapshot
      state.apply_move_unchecked(moves[index])
      value = minimax(state, depth - 1, current_alpha, beta, false)
      state.restore(saved)
      best = value if value > best
      current_alpha = value if value > current_alpha
      break if beta <= current_alpha

      index += 1
    end
    best
  end

  def self.minimize(state, moves, depth, alpha, beta)
    best = HIGH_BOUND
    current_beta = beta
    index = 0
    while index < moves.size
      saved = state.snapshot
      state.apply_move_unchecked(moves[index])
      value = minimax(state, depth - 1, alpha, current_beta, true)
      state.restore(saved)
      best = value if value < best
      current_beta = value if value < current_beta
      break if current_beta <= alpha

      index += 1
    end
    best
  end
end

# One root move per step, keeping exactly the reference root loop's order,
# alpha/beta bounds and tie-breaking. This lets the app bound each tick's work.
class ChessSearchSession
  PHASE_BEGIN_ROOT = 0
  PHASE_CHILD = 1
  PHASE_FINISH_ROOT = 2

  attr_reader :best_move, :depth

  def initialize(state, depth)
    @position = state.copy
    @moves = @position.legal_moves
    @depth = depth == 0 ? 1 : depth
    @maximizing = @position.turn == ChessState::COLOR_WHITE
    @index = 0
    @done = @moves.empty?
    @best_move = @moves.empty? ? nil : @moves[0]
    @best_value = @maximizing ? ChessSearch::LOW_BOUND : ChessSearch::HIGH_BOUND
    @alpha = ChessSearch::LOW_BOUND
    @beta = ChessSearch::HIGH_BOUND
    @fine = @depth == 2
    @phase = PHASE_BEGIN_ROOT
    @root_saved = nil
    @current_move = nil
    @current_value = 0
    @child_moves = []
    @child_index = 0
    @child_best = 0
    @child_alpha = 0
    @child_beta = 0
    @child_maximizing = false
  end

  def done? = @done

  # Does up to `units` small bounded slices of the search and answers self, or
  # nil if done. At depth 2 (the app's setting) one root move's opponent
  # replies are split across slices; other depths evaluate one root move per
  # slice. Both follow the reference root loop and tie-breaking.
  def step(units = 1)
    return nil if @done

    count = 0
    while count < units && !@done
      if @fine
        fine_step
      else
        coarse_step
      end
      count += 1
    end
    self
  end

  private

  def fine_step
    loop do
      case @phase
      when PHASE_BEGIN_ROOT
        return finish_fine_step if @index >= @moves.size

        begin_root_move
      when PHASE_CHILD
        child_step
        return
      when PHASE_FINISH_ROOT
        finish_fine_step
        return
      end
    end
  end

  def begin_root_move
    @current_move = @moves[@index]
    @root_saved = @position.snapshot
    @position.apply_move_unchecked(@current_move)
    @child_moves = @position.legal_moves
    @child_maximizing = !@maximizing
    if @child_moves.empty?
      @current_value = mate_or_stalemate_value(@position, @child_maximizing, @depth - 1)
      @phase = PHASE_FINISH_ROOT
    elsif @position.halfmove_clock >= 100
      @current_value = @position.evaluate
      @phase = PHASE_FINISH_ROOT
    else
      @child_best = @child_maximizing ? ChessSearch::LOW_BOUND : ChessSearch::HIGH_BOUND
      @child_alpha = @alpha
      @child_beta = @beta
      @child_index = 0
      @phase = PHASE_CHILD
    end
  end

  def mate_or_stalemate_value(position, maximizing, remaining_depth)
    return 0 unless position.in_check?(position.turn)

    if maximizing
      -900_000 - (remaining_depth * 1000)
    else
      900_000 + (remaining_depth * 1000)
    end
  end

  def child_step
    reply = @child_moves[@child_index]
    saved = @position.snapshot
    @position.apply_move_unchecked(reply)
    value = ChessSearch.minimax(@position, 0, @child_alpha, @child_beta, @maximizing)
    @position.restore(saved)
    if @child_maximizing
      @child_best = value if value > @child_best
      @child_alpha = value if value > @child_alpha
    else
      @child_best = value if value < @child_best
      @child_beta = value if value < @child_beta
    end
    @child_index += 1
    return unless @child_beta <= @child_alpha || @child_index >= @child_moves.size

    @current_value = @child_best
    @phase = PHASE_FINISH_ROOT
  end

  def finish_fine_step
    @position.restore(@root_saved) unless @root_saved.nil?
    @root_saved = nil
    if @maximizing
      record_maximizing(@current_value, @current_move)
    else
      record_minimizing(@current_value, @current_move)
    end
    @index += 1
    @done = true if @index >= @moves.size
    @phase = PHASE_BEGIN_ROOT
  end

  def coarse_step
    move = @moves[@index]
    @index += 1
    saved = @position.snapshot
    @position.apply_move_unchecked(move)
    value = ChessSearch.minimax(@position, @depth - 1, @alpha, @beta, !@maximizing)
    @position.restore(saved)

    if @maximizing
      record_maximizing(value, move)
    else
      record_minimizing(value, move)
    end
    @done = true if @index >= @moves.size
  end

  def record_maximizing(value, move)
    if value > @best_value
      @best_value = value
      @best_move = move
    end
    @alpha = value if value > @alpha
  end

  def record_minimizing(value, move)
    if value < @best_value
      @best_value = value
      @best_move = move
    end
    @beta = value if value < @beta
  end
end

# A short visual tween for one accepted move. The rules state has already
# applied the move; this only says where the moving, captured and castling
# pieces are drawn while the animation runs.
class ChessAnimation
  DURATION = 18 # Port.ticks (10 ms each): about 180 ms

  attr_reader :move, :piece, :captured_square, :captured_piece,
              :rook_from, :rook_to, :rook_piece, :started, :duration

  def initialize(move, piece, captured_square, captured_piece, rook_from, rook_to, rook_piece, started)
    @move = move
    @piece = piece
    @captured_square = captured_square
    @captured_piece = captured_piece
    @rook_from = rook_from
    @rook_to = rook_to
    @rook_piece = rook_piece
    @started = started
    @duration = DURATION
  end

  def elapsed(now) = now - @started

  def done?(now) = elapsed(now) >= @duration

  # Ease-out quadratic progress, scaled 0..256 for integer interpolation.
  def eased(now)
    spent = elapsed(now)
    return 256 if spent >= @duration
    return 0 if spent <= 0

    left = 256 - ((spent * 256) / @duration)
    256 - ((left * left) / 256)
  end
end

# The RubyOS window: board presentation, mouse and keyboard selection, the
# promotion chooser, mode switching and a non-blocking computer turn.
module ChessStart
  include StartScreenHost

  def start_game(players)
    @mode = players == 2 ? Chess::MODE_TWO_PLAYERS : Chess::MODE_COMPUTER
    new_game
    @start.close
    invalidate
  end

  def closed
    @closed = true
    @ai = nil
    @animation = nil
  end
end

class Chess < App
  include ChessStart

  MODE_TWO_PLAYERS = 0
  MODE_COMPUTER = 1

  FOCUS_BOARD = 0
  FOCUS_NEW_GAME = 1
  FOCUS_MODE = 2

  BUTTON_NEW_GAME = 0
  BUTTON_MODE = 1
  BUTTON_COUNT = 2

  # Modest difficulty: depth 2. On host Ruby 3.4, seven sampled depth-2 turns
  # took 24–203 ms in total, split into 16–60 ticks at AI_STEP_BUDGET = 8
  # (worst single slice about 1 ms; worst budgeted tick about 12 ms). The app
  # never runs search inside draw and clears pending work on restart or close.
  AI_DEPTH = 2
  AI_STEP_BUDGET = 8

  attr_reader :state, :mode, :selected, :cursor, :promo_moves, :promo_index,
              :legal_moves, :hot_cell, :hot_button, :hot_promo, :focus, :message,
              :last_move, :animation

  def title = 'Chess'
  def icon_glyph = 'K'
  def icon_color = 0xFF475569
  def initial_size = [620, 580]

  def initialize
    super
    @mode = MODE_TWO_PLAYERS
    @state = ChessState.new
    @legal_moves = @state.legal_moves
    @cursor = 12 # e2
    @selected = nil
    @promo_moves = nil
    @promo_from = -1
    @promo_to = -1
    @promo_index = 0
    @hot_cell = -1
    @hot_button = -1
    @hot_promo = -1
    @focus = FOCUS_BOARD
    @message = ''
    @ai = nil
    @closed = false
    @last_move = nil
    @animation = nil
    @pulse_slot = -1
    @painter = ChessPainter.new(self)
    @start = StartScreen.new(self, 'Choose a mode to begin')
  end

  # ---- actions ----

  def new_game
    @state = ChessState.new
    @legal_moves = @state.legal_moves
    @cursor = 12
    @selected = nil
    clear_promotion
    @ai = nil
    @animation = nil
    @last_move = nil
    @pulse_slot = -1
    @message = ''
    @focus = FOCUS_BOARD
    @hot_cell = -1
    @hot_button = -1
    @hot_promo = -1
    @closed = false
    invalidate
  end

  def toggle_mode
    @mode = @mode == MODE_TWO_PLAYERS ? MODE_COMPUTER : MODE_TWO_PLAYERS
    @ai = nil
    @animation = nil
    @selected = nil
    clear_promotion
    @message = ''
    invalidate
    maybe_start_ai
  end

  def thinking? = !@ai.nil?
  def promotion_open? = !@promo_moves.nil?

  def human_can_act?
    return false if @closed || @start.open? || terminal?
    return false unless human_turn?
    return false unless @ai.nil?

    true
  end

  def human_turn?
    @mode == MODE_TWO_PLAYERS || @state.turn == ChessState::COLOR_WHITE
  end

  def terminal? = @state.terminal?

  def click_square(square)
    return unless human_can_act?

    @focus = FOCUS_BOARD
    @cursor = square
    @message = ''
    if @selected
      matches = moves_between(@selected, square)
      unless matches.empty?
        choose_move(matches)
        return
      end
    end

    piece = @state.board[square]
    if piece != ChessState::EMPTY && ChessState.piece_color(piece) == @state.turn
      @selected = @selected == square ? nil : square
      @message = 'No legal moves for that piece.' if @selected && moves_from(square).empty?
    else
      @selected = nil
    end
    invalidate
  end

  def choose_move(matches)
    if matches.size == 1
      play_move(matches[0])
      return
    end
    @promo_moves = matches
    @promo_from = matches[0].from
    @promo_to = matches[0].to
    @promo_index = 0
    @selected = @promo_from
    @message = ''
    invalidate
  end

  def play_move(move)
    animation = animation_for(move)
    accepted = @state.apply_move(move)
    unless accepted
      @message = 'Illegal move.'
      invalidate
      return
    end
    @animation = animation
    @last_move = move
    @selected = nil
    clear_promotion
    @message = ''
    @cursor = move.to
    refresh_legal_moves
    invalidate
    maybe_start_ai
  end

  def animation_for(move)
    captured_square = captured_square_for(move)
    captured_piece = captured_square >= 0 ? @state.board[captured_square] : ChessState::EMPTY
    rook_from, rook_to = castling_rook_squares(move)
    rook_piece = rook_from >= 0 ? @state.board[rook_from] : ChessState::EMPTY
    ChessAnimation.new(move, @state.board[move.from], captured_square, captured_piece,
                       rook_from, rook_to, rook_piece, Port.ticks)
  end

  def captured_square_for(move)
    return -1 unless move.capture?
    return move.to unless move.en_passant?

    @state.turn == ChessState::COLOR_WHITE ? move.to - 8 : move.to + 8
  end

  def castling_rook_squares(move)
    return [-1, -1] unless move.castling?

    case move.to
    when 6 then [7, 5]
    when 2 then [0, 3]
    when 62 then [63, 61]
    when 58 then [56, 59]
    else [-1, -1]
    end
  end

  def refresh_legal_moves
    @legal_moves = @state.legal_moves
  end

  def moves_from(square)
    found = []
    index = 0
    while index < @legal_moves.size
      found << @legal_moves[index] if @legal_moves[index].from == square
      index += 1
    end
    found
  end

  def moves_between(from, to)
    found = []
    index = 0
    while index < @legal_moves.size
      move = @legal_moves[index]
      found << move if move.from == from && move.to == to
      index += 1
    end
    found
  end

  def clear_promotion
    @promo_moves = nil
    @promo_from = -1
    @promo_to = -1
    @promo_index = 0
  end

  def cancel_selection
    if @promo_moves
      clear_promotion
      @selected = nil
      @message = ''
    elsif @selected
      @selected = nil
      @message = ''
    end
    invalidate
  end

  def cancel_promotion
    clear_promotion
    @selected = nil
    @message = ''
    invalidate
  end

  def confirm_promotion
    move = @promo_moves[@promo_index]
    play_move(move)
  end

  def choose_promotion_type(piece_type)
    return unless @promo_moves

    index = 0
    while index < @promo_moves.size
      if @promo_moves[index].promo == piece_type
        @promo_index = index
        play_move(@promo_moves[index])
        return
      end
      index += 1
    end
  end

  def move_promotion_choice(delta)
    return unless @promo_moves

    count = @promo_moves.size
    @promo_index = (@promo_index + delta) % count
    invalidate
  end

  def maybe_start_ai
    return unless @mode == MODE_COMPUTER && !@closed
    return if terminal? || @state.turn != ChessState::COLOR_BLACK
    return if @legal_moves.empty?

    @selected = nil
    clear_promotion
    @message = ''
    @ai = ChessSearchSession.new(@state, AI_DEPTH)
    invalidate
  end

  # ---- events ----

  def tick
    return if @closed || start_tick?

    screen_fade_update
    advance_ai
    advance_animation
  end

  def advance_ai
    return if @ai.nil?

    @ai.step(AI_STEP_BUDGET)
    return unless @ai.done?

    move = @ai.best_move
    @ai = nil
    finish_computer_move(move)
  end

  def advance_animation
    if !@animation.nil?
      @animation = nil if @animation.done?(Port.ticks)
      invalidate
    elsif @state.status == ChessState::CHECK
      pulse_slot = (Port.ticks / 3) % 30
      if pulse_slot != @pulse_slot
        @pulse_slot = pulse_slot
        invalidate
      end
    else
      @pulse_slot = -1
    end
  end

  def finish_computer_move(move)
    if move.nil?
      @message = 'Computer has no move.'
      invalidate
      return
    end
    animation = animation_for(move)
    unless @state.apply_move(move)
      @message = 'Computer move was rejected.'
      invalidate
      return
    end
    @animation = animation
    @last_move = move
    @selected = nil
    clear_promotion
    @message = ''
    @cursor = move.to
    refresh_legal_moves
    invalidate
  end

  def resized(_width, _height)
    invalidate
  end

  def key(event)
    return if @closed

    return if start_key?(event)

    if @promo_moves
      promotion_key(event)
      return
    end

    case event.name
    when 'left', 'a' then move_cursor(-1, 0)
    when 'right', 'd' then move_cursor(1, 0)
    when 'up', 'w' then move_cursor(0, 1)
    when 'down', 's' then move_cursor(0, -1)
    when 'enter', 'space' then activate_focus
    when 'esc' then cancel_selection
    when 'n' then new_game
    when 'm' then toggle_mode
    when 'tab' then cycle_focus
    end
  end

  def promotion_key(event)
    case event.name
    when 'left' then move_promotion_choice(-1)
    when 'right' then move_promotion_choice(1)
    when 'enter', 'space' then confirm_promotion
    when 'esc' then cancel_promotion
    else promotion_letter(event)
    end
  end

  def promotion_letter(event)
    char = event.char.to_s.downcase
    char = event.name.to_s if char.empty?
    case char
    when 'q' then choose_promotion_type(ChessState::PIECE_QUEEN)
    when 'r' then choose_promotion_type(ChessState::PIECE_ROOK)
    when 'b' then choose_promotion_type(ChessState::PIECE_BISHOP)
    when 'n' then choose_promotion_type(ChessState::PIECE_KNIGHT)
    end
  end

  def move_cursor(across, down)
    file = ((@cursor & 7) + across).clamp(0, 7)
    rank = ((@cursor >> 3) + down).clamp(0, 7)
    @cursor = (rank * 8) + file
    @focus = FOCUS_BOARD
    @message = ''
    invalidate
  end

  def cycle_focus
    @focus = (@focus + 1) % 3
    @message = ''
    invalidate
  end

  def activate_focus
    case @focus
    when FOCUS_NEW_GAME then new_game
    when FOCUS_MODE then toggle_mode
    else activate_board
    end
  end

  def activate_board
    if terminal?
      @message = 'Game over. Press N for a new game.'
      invalidate
    elsif !human_can_act?
      @message = @mode == MODE_COMPUTER && @state.turn == ChessState::COLOR_BLACK ? 'Computer is thinking...' : ''
      invalidate
    else
      click_square(@cursor)
    end
  end

  def mouse(event)
    return if start_mouse?(event)

    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    case event.kind
    when 'move' then hover_at(event.x, event.y)
    when 'down' then press_at(event.x, event.y)
    end
  end

  def clear_hover
    return if @hot_cell < 0 && @hot_button < 0 && @hot_promo < 0

    @hot_cell = -1
    @hot_button = -1
    @hot_promo = -1
    invalidate
  end

  def hover_at(x, y)
    cell = -1
    button = -1
    promo = -1
    if @promo_moves
      promo = promo_button_at(x, y)
    else
      cell = cell_at(x, y)
      button = button_at(x, y)
    end
    return if cell == @hot_cell && button == @hot_button && promo == @hot_promo

    @hot_cell = cell
    @hot_button = button
    @hot_promo = promo
    invalidate
  end

  def press_at(x, y)
    @focus = FOCUS_BOARD
    if @promo_moves
      index = promo_button_at(x, y)
      if index >= 0
        @promo_index = index
        confirm_promotion
      end
      return
    end
    button = button_at(x, y)
    if button == BUTTON_NEW_GAME
      @focus = FOCUS_NEW_GAME
      new_game
    elsif button == BUTTON_MODE
      @focus = FOCUS_MODE
      toggle_mode
    else
      cell = cell_at(x, y)
      click_square(cell) if cell >= 0
    end
  end

  # ---- geometry ----

  def compact? = height < 340 || width < 330
  def margin = width < 280 ? 8 : 16
  def header_h = compact? ? 24 : 62
  def footer_h = compact? ? 34 : 70

  def cell_size
    across = width - (2 * margin)
    down = height - header_h - footer_h - 6
    side = across < down ? across : down
    side = 8 if side < 8
    size = side / 8
    size < 1 ? 1 : size
  end

  def board_px = cell_size * 8
  def board_left = (width - board_px) / 2

  def board_top
    room = height - header_h - footer_h - board_px
    offset = room / 2
    offset = 0 if offset < 0
    header_h + offset
  end

  def square_x(square) = board_left + ((square & 7) * cell_size)
  def square_y(square) = board_top + ((7 - (square >> 3)) * cell_size)

  def cell_at(x, y)
    return -1 if x < board_left || y < board_top

    file = (x - board_left) / cell_size
    row = (y - board_top) / cell_size
    return -1 if file < 0 || file > 7 || row < 0 || row > 7

    ((7 - row) * 8) + file
  end

  def button_h = compact? ? 22 : 32
  def button_y = height - footer_h + (compact? ? 5 : 8)

  def button_w
    room = width - (2 * margin)
    size = (room - 8) / 2
    size > 150 ? 150 : size
  end

  def button_x(index)
    total = (2 * button_w) + 8
    ((width - total) / 2) + (index * (button_w + 8))
  end

  def button_rect(index) = [button_x(index), button_y, button_w, button_h]

  def button_at(x, y)
    index = 0
    while index < BUTTON_COUNT
      return index if UI.inside?(button_rect(index), x, y)

      index += 1
    end
    -1
  end

  def promo_panel_rect
    panel_w = width - (2 * margin)
    panel_w = 380 if panel_w > 380
    panel_w = 120 if panel_w < 120
    panel_h = compact? ? 30 : 64
    center_x = board_left + (board_px / 2)
    center_y = board_top + (board_px / 2)
    x = center_x - (panel_w / 2)
    x = margin if x < margin
    x = width - margin - panel_w if x + panel_w > width - margin
    y = center_y - (panel_h / 2)
    y = 2 if y < 2
    [x, y, panel_w, panel_h]
  end

  def promo_button_rect(index)
    x, y, w, h = promo_panel_rect
    pad = compact? ? 4 : 8
    gap = compact? ? 4 : 8
    top_pad = compact? ? pad : pad + 16
    button_w = (w - (2 * pad) - (3 * gap)) / 4
    button_h = h - (2 * pad) - (compact? ? 0 : 16)
    [x + pad + (index * (button_w + gap)), y + top_pad, button_w, button_h]
  end

  def promo_button_at(x, y)
    return -1 unless @promo_moves

    index = 0
    while index < @promo_moves.size
      return index if UI.inside?(promo_button_rect(index), x, y)

      index += 1
    end
    -1
  end

  # ---- drawing ----

  def draw(canvas)
    return if start_draw?(canvas)

    @painter.draw(canvas)
    draw_screen_fade_in(canvas)
  end
end

# Vector-style pieces drawn with Canvas primitives. Each piece uses its own
# normalized box: an enlarged outline pass is covered by the fill pass, then
# translucent shading bands, highlights and ink details add depth. Pawns sit
# in a smaller box than the major pieces.
module ChessPieces
  WHITE_FILL = 0xFFF8F1E5
  WHITE_INK = 0xFF2B2118
  WHITE_SHADE = 0xFF9A7E5B
  WHITE_LIGHT = 0xFFFFFFFF
  BLACK_FILL = 0xFF29221F
  BLACK_INK = 0xFFF8F1E5
  BLACK_SHADE = 0xFF000000
  BLACK_LIGHT = 0xFFC9BDB4
  TINY_SIZE = 10
  DETAIL_SIZE = 18

  def self.draw(canvas, piece, x, y, size, alpha = 255)
    kind = ChessState.piece_type(piece)
    white = ChessState.white_piece?(piece)
    fill = tint(white ? WHITE_FILL : BLACK_FILL, alpha)
    ink = tint(white ? WHITE_INK : BLACK_INK, alpha)
    return draw_tiny(canvas, x, y, size, fill, ink) if size < TINY_SIZE

    box = layout(kind, x, y, size)
    draw_shapes(canvas, kind, box, ink, edge_for(box[2]))
    draw_shapes(canvas, kind, box, fill, 0)
    return if box[2] < DETAIL_SIZE

    draw_shading(canvas, kind, box, white, alpha)
    draw_details(canvas, kind, box, ink)
  end

  def self.tint(color, alpha)
    alpha >= 255 ? color : Gfx.alpha(color, alpha)
  end

  def self.veil(color, strength, alpha)
    amount = (strength * alpha) / 255
    amount >= 255 ? color : Gfx.alpha(color, amount)
  end

  def self.shade(white, alpha, strength = 100)
    weight = white ? strength : (strength + 60)
    veil(white ? WHITE_SHADE : BLACK_SHADE, weight, alpha)
  end

  def self.light(white, alpha, strength = 140)
    weight = white ? strength : (strength - 50)
    veil(white ? WHITE_LIGHT : BLACK_LIGHT, weight, alpha)
  end

  def self.edge_for(size)
    return 3 if size >= 64
    return 2 if size >= 32

    1
  end

  def self.draw_tiny(canvas, x, y, size, fill, ink)
    cx = x + (size / 2)
    cy = y + (size / 2)
    radius = size / 2
    radius = 1 if radius < 1
    canvas.circle(cx, cy, radius, ink)
    canvas.circle(cx, cy, radius - 1 < 1 ? 1 : radius - 1, fill)
  end

  # The square box [x, y, side] a piece of kind occupies inside a cell.
  def self.layout(kind, x, y, size)
    side = [(size * piece_scale(kind)) / 100, 1].max
    inset = (size - side) / 2
    [x + inset, y + inset, side]
  end

  def self.piece_scale(kind)
    case kind
    when ChessState::PIECE_PAWN then 72
    when ChessState::PIECE_KNIGHT then 94
    when ChessState::PIECE_BISHOP, ChessState::PIECE_ROOK then 92
    when ChessState::PIECE_QUEEN then 98
    else 100
    end
  end

  def self.pt(origin, size, pct) = origin + ((size * pct) / 100)
  def self.dim(size, pct) = [(size * pct) / 100, 1].max

  def self.triangle(canvas, x0, y0, x1, y1, x2, y2, color, grow)
    return canvas.tri(x0, y0, x1, y1, x2, y2, color) if grow == 0

    cx = (x0 + x1 + x2) / 3
    cy = (y0 + y1 + y2) / 3
    canvas.tri(x0 + spread(x0, cx, grow), y0 + spread(y0, cy, grow),
               x1 + spread(x1, cx, grow), y1 + spread(y1, cy, grow),
               x2 + spread(x2, cx, grow), y2 + spread(y2, cy, grow), color)
  end

  def self.spread(value, center, grow)
    return -grow if value < center
    return grow if value > center

    0
  end

  # Normalized shape helpers: coordinates are percentages of the piece box.
  def self.rr(canvas, box, x0, y0, x1, y1, radius, color, grow)
    bx = box[0]
    by = box[1]
    bs = box[2]
    canvas.rrect(pt(bx, bs, x0) - grow, pt(by, bs, y0) - grow,
                 dim(bs, x1 - x0) + (2 * grow), dim(bs, y1 - y0) + (2 * grow),
                 dim(bs, radius), color)
  end

  def self.ci(canvas, box, cx, cy, radius, color, grow)
    bs = box[2]
    canvas.circle(pt(box[0], bs, cx), pt(box[1], bs, cy), dim(bs, radius) + grow, color)
  end

  def self.tr(canvas, box, x0, y0, x1, y1, x2, y2, color, grow)
    bs = box[2]
    triangle(canvas, pt(box[0], bs, x0), pt(box[1], bs, y0),
             pt(box[0], bs, x1), pt(box[1], bs, y1),
             pt(box[0], bs, x2), pt(box[1], bs, y2), color, grow)
  end

  def self.ln(canvas, box, x0, y0, x1, y1, color)
    bs = box[2]
    canvas.line(pt(box[0], bs, x0), pt(box[1], bs, y0),
                pt(box[0], bs, x1), pt(box[1], bs, y1), color)
  end

  def self.draw_shapes(canvas, kind, box, color, grow)
    case kind
    when ChessState::PIECE_PAWN then pawn_shapes(canvas, box, color, grow)
    when ChessState::PIECE_KNIGHT then knight_shapes(canvas, box, color, grow)
    when ChessState::PIECE_BISHOP then bishop_shapes(canvas, box, color, grow)
    when ChessState::PIECE_ROOK then rook_shapes(canvas, box, color, grow)
    when ChessState::PIECE_QUEEN then queen_shapes(canvas, box, color, grow)
    when ChessState::PIECE_KING then king_shapes(canvas, box, color, grow)
    end
  end

  def self.pawn_shapes(canvas, box, color, grow)
    ci(canvas, box, 50, 25, 14, color, grow)
    rr(canvas, box, 37, 37, 63, 45, 4, color, grow)
    rr(canvas, box, 44, 41, 56, 64, 6, color, grow)
    tr(canvas, box, 50, 47, 29, 84, 71, 84, color, grow)
    rr(canvas, box, 31, 77, 69, 86, 3, color, grow)
    rr(canvas, box, 24, 84, 76, 95, 5, color, grow)
  end

  def self.knight_shapes(canvas, box, color, grow)
    rr(canvas, box, 20, 84, 80, 95, 5, color, grow)
    rr(canvas, box, 27, 77, 73, 86, 3, color, grow)
    rr(canvas, box, 39, 40, 69, 83, 8, color, grow)
    tr(canvas, box, 46, 16, 20, 50, 40, 62, color, grow)
    ci(canvas, box, 21, 51, 6, color, grow)
    ci(canvas, box, 47, 31, 15, color, grow)
    ci(canvas, box, 38, 55, 8, color, grow)
    tr(canvas, box, 41, 24, 47, 5, 56, 25, color, grow)
    tr(canvas, box, 56, 22, 73, 44, 71, 82, color, grow)
  end

  def self.bishop_shapes(canvas, box, color, grow)
    rr(canvas, box, 22, 84, 78, 95, 5, color, grow)
    rr(canvas, box, 30, 77, 70, 86, 3, color, grow)
    tr(canvas, box, 50, 48, 30, 84, 70, 84, color, grow)
    rr(canvas, box, 42, 48, 58, 74, 7, color, grow)
    rr(canvas, box, 34, 45, 66, 54, 4, color, grow)
    ci(canvas, box, 50, 31, 14, color, grow)
    tr(canvas, box, 50, 13, 37, 36, 63, 36, color, grow)
    ci(canvas, box, 50, 10, 3, color, grow)
  end

  def self.rook_shapes(canvas, box, color, grow)
    rr(canvas, box, 22, 84, 78, 95, 5, color, grow)
    rr(canvas, box, 29, 77, 71, 86, 3, color, grow)
    rr(canvas, box, 30, 41, 70, 84, 5, color, grow)
    rr(canvas, box, 27, 39, 73, 47, 4, color, grow)
    rr(canvas, box, 25, 27, 75, 39, 3, color, grow)
    rr(canvas, box, 25, 12, 37, 31, 2, color, grow)
    rr(canvas, box, 44, 12, 56, 31, 2, color, grow)
    rr(canvas, box, 63, 12, 75, 31, 2, color, grow)
  end

  def self.queen_shapes(canvas, box, color, grow)
    rr(canvas, box, 20, 84, 80, 95, 6, color, grow)
    rr(canvas, box, 27, 77, 73, 86, 3, color, grow)
    tr(canvas, box, 50, 46, 25, 84, 75, 84, color, grow)
    rr(canvas, box, 43, 46, 57, 64, 8, color, grow)
    rr(canvas, box, 31, 48, 69, 57, 4, color, grow)
    rr(canvas, box, 29, 34, 71, 50, 5, color, grow)
    tr(canvas, box, 32, 40, 18, 25, 42, 38, color, grow)
    tr(canvas, box, 41, 39, 35, 19, 50, 37, color, grow)
    tr(canvas, box, 47, 37, 50, 12, 54, 37, color, grow)
    tr(canvas, box, 50, 37, 65, 19, 59, 39, color, grow)
    tr(canvas, box, 58, 38, 82, 25, 69, 40, color, grow)
    ci(canvas, box, 18, 24, 4, color, grow)
    ci(canvas, box, 35, 18, 4, color, grow)
    ci(canvas, box, 50, 11, 4, color, grow)
    ci(canvas, box, 65, 18, 4, color, grow)
    ci(canvas, box, 82, 24, 4, color, grow)
  end

  def self.king_shapes(canvas, box, color, grow)
    rr(canvas, box, 20, 84, 80, 95, 6, color, grow)
    rr(canvas, box, 27, 77, 73, 86, 3, color, grow)
    tr(canvas, box, 50, 45, 25, 84, 75, 84, color, grow)
    rr(canvas, box, 43, 45, 57, 64, 8, color, grow)
    rr(canvas, box, 31, 48, 69, 57, 4, color, grow)
    rr(canvas, box, 31, 35, 69, 50, 5, color, grow)
    rr(canvas, box, 46, 8, 54, 37, 2, color, grow)
    rr(canvas, box, 35, 16, 65, 24, 2, color, grow)
  end

  def self.draw_shading(canvas, kind, box, white, alpha)
    case kind
    when ChessState::PIECE_PAWN then pawn_shading(canvas, box, white, alpha)
    when ChessState::PIECE_KNIGHT then knight_shading(canvas, box, white, alpha)
    when ChessState::PIECE_BISHOP then bishop_shading(canvas, box, white, alpha)
    when ChessState::PIECE_ROOK then rook_shading(canvas, box, white, alpha)
    when ChessState::PIECE_QUEEN then queen_shading(canvas, box, white, alpha)
    when ChessState::PIECE_KING then king_shading(canvas, box, white, alpha)
    end
  end

  def self.shade_base(canvas, box, white, alpha, x0, x1, sx0, sx1)
    l = light(white, alpha, 120)
    s = shade(white, alpha, 90)
    rr(canvas, box, x0 + 2, 85, x1 - 2, 88, 2, l, 0)
    rr(canvas, box, x0 + 2, 91, x1 - 2, 93, 2, s, 0)
    rr(canvas, box, sx0 + 2, 78, sx1 - 2, 81, 1, l, 0)
    rr(canvas, box, sx0 + 2, 83, sx1 - 2, 85, 1, s, 0)
  end

  def self.pawn_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    tr(canvas, box, 50, 49, 67, 82, 55, 82, s, 0)
    tr(canvas, box, 49, 53, 34, 82, 44, 82, l, 0)
    rr(canvas, box, 45, 44, 50, 62, 2, l, 0)
    rr(canvas, box, 52, 44, 55, 63, 1, s, 0)
    ci(canvas, box, 45, 20, 4, l, 0)
    ci(canvas, box, 56, 30, 5, s, 0)
    rr(canvas, box, 39, 38, 61, 40, 1, l, 0)
    shade_base(canvas, box, white, alpha, 24, 76, 31, 69)
  end

  def self.knight_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    rr(canvas, box, 57, 48, 67, 80, 5, s, 0)
    rr(canvas, box, 42, 54, 47, 78, 2, l, 0)
    ci(canvas, box, 43, 26, 5, l, 0)
    ci(canvas, box, 20, 49, 2, l, 0)
    tr(canvas, box, 58, 28, 67, 44, 63, 46, l, 0)
    shade_base(canvas, box, white, alpha, 20, 80, 27, 73)
  end

  def self.bishop_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    tr(canvas, box, 50, 50, 67, 82, 55, 82, s, 0)
    tr(canvas, box, 49, 54, 35, 82, 45, 82, l, 0)
    rr(canvas, box, 44, 50, 48, 70, 2, l, 0)
    rr(canvas, box, 53, 50, 56, 70, 1, s, 0)
    ci(canvas, box, 45, 25, 4, l, 0)
    ci(canvas, box, 56, 35, 5, s, 0)
    tr(canvas, box, 49, 19, 43, 34, 47, 34, l, 0)
    tr(canvas, box, 52, 20, 58, 34, 54, 34, s, 0)
    rr(canvas, box, 36, 46, 64, 48, 1, l, 0)
    rr(canvas, box, 36, 51, 64, 53, 1, s, 0)
    shade_base(canvas, box, white, alpha, 22, 78, 30, 70)
  end

  def self.rook_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    rr(canvas, box, 32, 44, 39, 82, 3, l, 0)
    rr(canvas, box, 61, 44, 68, 82, 3, s, 0)
    rr(canvas, box, 29, 40, 71, 42, 1, l, 0)
    rr(canvas, box, 29, 45, 71, 46, 1, s, 0)
    rr(canvas, box, 27, 28, 73, 31, 2, l, 0)
    rr(canvas, box, 27, 36, 73, 38, 1, s, 0)
    rr(canvas, box, 26, 13, 36, 16, 1, l, 0)
    rr(canvas, box, 45, 13, 55, 16, 1, l, 0)
    rr(canvas, box, 64, 13, 74, 16, 1, l, 0)
    shade_base(canvas, box, white, alpha, 22, 78, 29, 71)
  end

  def self.queen_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    tr(canvas, box, 50, 48, 71, 82, 55, 82, s, 0)
    tr(canvas, box, 49, 52, 31, 82, 44, 82, l, 0)
    rr(canvas, box, 44, 48, 48, 62, 2, l, 0)
    rr(canvas, box, 53, 48, 56, 62, 1, s, 0)
    rr(canvas, box, 33, 49, 67, 51, 1, l, 0)
    rr(canvas, box, 33, 54, 67, 56, 1, s, 0)
    rr(canvas, box, 31, 35, 69, 38, 2, l, 0)
    rr(canvas, box, 31, 46, 69, 48, 2, s, 0)
    tr(canvas, box, 50, 18, 48, 35, 51, 35, l, 0)
    ci(canvas, box, 17, 23, 1, l, 0)
    ci(canvas, box, 34, 17, 1, l, 0)
    ci(canvas, box, 49, 10, 1, l, 0)
    ci(canvas, box, 64, 17, 1, l, 0)
    ci(canvas, box, 81, 23, 1, l, 0)
    shade_base(canvas, box, white, alpha, 20, 80, 27, 73)
  end

  def self.king_shading(canvas, box, white, alpha)
    s = shade(white, alpha)
    l = light(white, alpha)
    tr(canvas, box, 50, 47, 71, 82, 55, 82, s, 0)
    tr(canvas, box, 49, 51, 31, 82, 44, 82, l, 0)
    rr(canvas, box, 44, 47, 48, 62, 2, l, 0)
    rr(canvas, box, 53, 47, 56, 62, 1, s, 0)
    rr(canvas, box, 33, 49, 67, 51, 1, l, 0)
    rr(canvas, box, 33, 54, 67, 56, 1, s, 0)
    rr(canvas, box, 33, 36, 67, 39, 2, l, 0)
    rr(canvas, box, 33, 46, 67, 48, 2, s, 0)
    rr(canvas, box, 47, 11, 49, 34, 1, l, 0)
    rr(canvas, box, 51, 12, 53, 34, 1, s, 0)
    rr(canvas, box, 37, 17, 63, 19, 1, l, 0)
    rr(canvas, box, 37, 21, 63, 23, 1, s, 0)
    shade_base(canvas, box, white, alpha, 20, 80, 27, 73)
  end

  def self.draw_details(canvas, kind, box, ink)
    case kind
    when ChessState::PIECE_KNIGHT
      ci(canvas, box, 40, 34, 2, ink, 0)
      ln(canvas, box, 25, 52, 30, 54, ink)
    when ChessState::PIECE_BISHOP
      ln(canvas, box, 43, 27, 57, 41, ink)
    end
  end
end

# Drawing for the Chess app, separated from the App's input and search state.
class ChessPainter
  MODE_TWO_PLAYERS = Chess::MODE_TWO_PLAYERS
  MODE_COMPUTER = Chess::MODE_COMPUTER
  FOCUS_BOARD = Chess::FOCUS_BOARD
  FOCUS_NEW_GAME = Chess::FOCUS_NEW_GAME
  FOCUS_MODE = Chess::FOCUS_MODE
  BUTTON_NEW_GAME = Chess::BUTTON_NEW_GAME
  BUTTON_MODE = Chess::BUTTON_MODE
  BUTTON_COUNT = Chess::BUTTON_COUNT
  AI_DEPTH = Chess::AI_DEPTH

  LIGHT_SQUARE = 0xFFEEDFCB
  DARK_SQUARE = 0xFFB58863
  FILES = %w[a b c d e f g h].freeze
  COORD_LIGHT = 0xFFE6D2B5
  COORD_DARK = 0xFF7A5538
  CHECK_COLOR = 0xFFE5484D

  def initialize(app)
    @app = app
  end

  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_board(canvas)
    draw_footer(canvas)
    draw_promotion(canvas) if promo_moves
  end

  def state = @app.state
  def mode = @app.mode
  def selected = @app.selected
  def cursor = @app.cursor
  def last_move = @app.last_move
  def animation = @app.animation
  def legal_moves = @app.legal_moves
  def promo_moves = @app.promo_moves
  def promo_index = @app.promo_index
  def hot_cell = @app.hot_cell
  def hot_button = @app.hot_button
  def hot_promo = @app.hot_promo
  def focus = @app.focus
  def message = @app.message
  def thinking? = @app.thinking?
  def width = @app.width
  def height = @app.height
  def compact? = @app.compact?
  def margin = @app.margin
  def header_h = @app.header_h
  def footer_h = @app.footer_h
  def cell_size = @app.cell_size
  def board_px = @app.board_px
  def board_left = @app.board_left
  def board_top = @app.board_top
  def square_x(square) = @app.square_x(square)
  def square_y(square) = @app.square_y(square)
  def button_rect(index) = @app.button_rect(index)
  def promo_panel_rect = @app.promo_panel_rect
  def promo_button_rect(index) = @app.promo_button_rect(index)

  def draw_header(canvas)
    if compact?
      UI.text_fit(canvas, margin, (header_h - canvas.font_h(Gfx::SMALL)) / 2,
                  status_text, width - (2 * margin), status_color, Gfx::SMALL)
    else
      canvas.text_center(0, 10, width, 26, status_text, status_color, Gfx::TITLE)
      canvas.text_center(0, 40, width, 18, info_text, info_color, Gfx::UI)
    end
  end

  def status_text
    case state.status
    when ChessState::CHECKMATE
      winner = state.turn == ChessState::COLOR_WHITE ? 'Black' : 'White'
      "Checkmate — #{winner} wins"
    when ChessState::STALEMATE then 'Stalemate — draw'
    when ChessState::DRAW_50_MOVE then 'Draw by 50-move rule'
    else
      side = state.turn == ChessState::COLOR_WHITE ? 'White' : 'Black'
      if @ai
        "Computer (depth #{AI_DEPTH}) is thinking..."
      elsif state.status == ChessState::CHECK
        "#{side} to move — check"
      else
        "#{side} to move"
      end
    end
  end

  def status_color
    case state.status
    when ChessState::CHECKMATE then Theme::GREEN
    when ChessState::STALEMATE, ChessState::DRAW_50_MOVE then Theme::DIM
    when ChessState::CHECK then Theme::YELLOW
    else Theme::TEXT
    end
  end

  def info_text
    return message unless message.empty?

    if mode == MODE_COMPUTER
      "vs Computer — depth #{AI_DEPTH}"
    else
      'Two players'
    end
  end

  def info_color
    message.empty? ? Theme::DIM : Theme::YELLOW
  end

  def draw_board(canvas)
    canvas.fill(board_left - 2, board_top - 2, board_px + 4, board_px + 4, Theme::BORDER)
    hints = hint_map
    cursor_square = -1
    if selected
      cursor_square = selected
    elsif focus == FOCUS_BOARD && !promo_moves
      cursor_square = cursor
    end
    last = last_move
    check_sq = check_square
    pulse = check_pulse_weight
    anim = animation
    now = Port.ticks
    active = !anim.nil? && !anim.done?(now)
    active_anim = active ? anim : nil
    row = 0
    while row < 8
      file = 0
      while file < 8
        square = ((7 - row) * 8) + file
        draw_square(canvas, square, hints, cursor_square, last, check_sq, pulse, active_anim)
        file += 1
      end
      row += 1
    end
    draw_animation(canvas, anim, anim.eased(now)) if active
  end

  def check_square
    return -1 unless state.status == ChessState::CHECK

    king = state.find_king(state.turn)
    king.nil? ? -1 : king
  end

  def check_pulse_weight
    return 0 unless state.status == ChessState::CHECK

    phase = Port.ticks % 90
    wave = phase < 45 ? phase : 90 - phase
    30 + ((wave * 3) / 2)
  end

  def hint_map
    hints = Array.new(ChessState::BOARD_SQUARES, 0)
    return hints if selected.nil?

    index = 0
    while index < legal_moves.size
      move = legal_moves[index]
      if move.from == selected
        hints[move.to] = move.capture? ? 2 : 1
      end
      index += 1
    end
    hints
  end

  def draw_square(canvas, square, hints, cursor_square, last, check_sq, pulse, anim)
    x = square_x(square)
    y = square_y(square)
    size = cell_size
    color = square_fill(square, last, check_sq, pulse)
    canvas.fill(x, y, size, size, color)
    piece = state.board[square]
    visible = piece != ChessState::EMPTY && !hidden_piece_square?(square, anim)
    ChessPieces.draw(canvas, piece, x, y, size) if visible
    draw_hint(canvas, x, y, size, hints[square])
    draw_coordinates(canvas, square, x, y, size)
    return if size < 8

    canvas.rrect_line(x + 1, y + 1, size - 2, size - 2, 3, Theme.accent) if square == selected
    return unless square == cursor_square

    UI.focus_ring(canvas, x + 1, y + 1, size - 2, size - 2, 2)
  end

  def square_fill(square, last, check_sq, pulse)
    parity = ((square & 7) + (square >> 3)) & 1
    color = parity == 0 ? DARK_SQUARE : LIGHT_SQUARE
    color = last_move_fill(color, square, last) unless last.nil?
    color = Gfx.mix256(color, CHECK_COLOR, pulse) if square == check_sq && pulse > 0
    color = Gfx.mix256(color, Theme.accent, 90) if square == selected
    color = Gfx.mix256(color, 0xFFFFFFFF, 31) if square == hot_cell && promo_moves.nil?
    color
  end

  def last_move_fill(color, square, last)
    return Gfx.mix256(color, Theme::YELLOW, 56) if square == last.from
    return Gfx.mix256(color, Theme::YELLOW, 88) if square == last.to

    color
  end

  def hidden_piece_square?(square, anim)
    return false if anim.nil?
    return true if square == anim.move.to

    anim.rook_from >= 0 && square == anim.rook_to
  end

  def draw_coordinates(canvas, square, x, y, size)
    return if size < 28

    file = square & 7
    rank = square >> 3
    on_dark = (((file + rank) & 1) == 0)
    label = on_dark ? COORD_LIGHT : COORD_DARK
    font = Gfx::SMALL
    pad = size >= 40 ? 3 : 2
    draw_file_label(canvas, file, x + size, y + size, pad, label, font) if rank == 0
    return unless file == 0

    canvas.text(x + pad, y + pad, (rank + 1).to_s, label, font)
  end

  def draw_file_label(canvas, file, right, bottom, pad, color, font)
    letter = FILES[file]
    width = canvas.text_w(letter, font)
    canvas.text(right - width - pad, bottom - canvas.font_h(font) - pad, letter, color, font)
  end

  def draw_animation(canvas, anim, eased)
    draw_captured_piece(canvas, anim, eased)
    draw_tween_piece(canvas, anim.piece, anim.move.from, anim.move.to, eased)
    return if anim.rook_from < 0

    draw_tween_piece(canvas, anim.rook_piece, anim.rook_from, anim.rook_to, eased)
  end

  def draw_tween_piece(canvas, piece, from, to, eased)
    from_x = square_x(from)
    from_y = square_y(from)
    to_x = square_x(to)
    to_y = square_y(to)
    x = from_x + (((to_x - from_x) * eased) / 256)
    y = from_y + (((to_y - from_y) * eased) / 256)
    ChessPieces.draw(canvas, piece, x, y, cell_size)
  end

  def draw_captured_piece(canvas, anim, eased)
    return if anim.captured_piece == ChessState::EMPTY || anim.captured_square < 0

    alpha = 255 - ((eased * 255) / 256)
    return if alpha <= 0

    scale = 256 - ((eased * 120) / 256)
    size = (cell_size * scale) / 256
    size = 1 if size < 1
    cx = square_x(anim.captured_square) + (cell_size / 2)
    cy = square_y(anim.captured_square) + (cell_size / 2)
    ChessPieces.draw(canvas, anim.captured_piece, cx - (size / 2), cy - (size / 2), size, alpha)
  end

  def draw_hint(canvas, x, y, size, hint)
    return if hint == 0

    center_x = x + (size / 2)
    center_y = y + (size / 2)
    if hint == 2
      inset = size >= 16 ? 2 : 1
      width = size - (2 * inset)
      canvas.rrect_line(x + inset, y + inset, width, width, 3, Theme.accent) if width > 1
    else
      radius = size / 10
      radius = 2 if radius < 2
      canvas.circle(center_x, center_y, radius, Theme.accent)
    end
  end

  def draw_footer(canvas)
    labels = footer_labels
    index = 0
    while index < BUTTON_COUNT
      x, y, w, h = button_rect(index)
      primary = index == BUTTON_MODE && mode == MODE_COMPUTER
      canvas.button(x, y, w, h, labels[index], hot: hot_button == index, primary: primary)
      wanted_focus = index == BUTTON_NEW_GAME ? FOCUS_NEW_GAME : FOCUS_MODE
      UI.focus_ring(canvas, x, y, w, h, 7) if focus == wanted_focus && !promo_moves
      index += 1
    end
    draw_hint_line(canvas) unless compact?
  end

  def footer_labels
    if compact?
      mode == MODE_TWO_PLAYERS ? %w[New 2P] : %w[New CPU]
    elsif mode == MODE_TWO_PLAYERS
      ['New Game', 'Two Players']
    else
      ['New Game', 'vs Computer']
    end
  end

  def draw_hint_line(canvas)
    text = footer_hint
    room = width - (2 * margin)
    hint_w = canvas.text_w(text, Gfx::SMALL)
    y = height - 21
    if hint_w <= room
      canvas.text((width - hint_w) / 2, y, text, Theme::DIM, Gfx::SMALL)
    else
      UI.text_fit(canvas, margin, y, text, room, Theme::DIM, Gfx::SMALL)
    end
  end

  def footer_hint
    if promo_moves
      'Choose promotion: Q R B N  •  ← → + Enter  •  Esc cancel'
    elsif state.terminal?
      'N new game  •  M two players / computer  •  Tab buttons'
    else
      'Arrows/WASD move  •  Enter select  •  Esc cancel  •  N new  •  M mode  •  Tab focus'
    end
  end

  def promotion_label(index, width)
    type = promo_moves[index].promo
    letter = ChessState.letter_for(type)
    return letter if compact? || width < 74

    case type
    when ChessState::PIECE_QUEEN then 'Queen'
    when ChessState::PIECE_ROOK then 'Rook'
    when ChessState::PIECE_BISHOP then 'Bishop'
    else 'Knight'
    end
  end

  def draw_promotion(canvas)
    x, y, w, h = promo_panel_rect
    canvas.shadow(x, y, w, h, 10, 12, 90)
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    canvas.rrect_line(x, y, w, h, 10, Theme::BORDER)
    canvas.text(x + 12, y + 6, 'Promote to:', Theme::TEXT, Gfx::SMALL) unless compact?
    index = 0
    while index < promo_moves.size
      bx, by, bw, bh = promo_button_rect(index)
      label = promotion_label(index, bw)
      canvas.button(bx, by, bw, bh, label, hot: hot_promo == index, primary: index == promo_index)
      UI.focus_ring(canvas, bx, by, bw, bh, 7) if index == promo_index
      index += 1
    end
  end
end
