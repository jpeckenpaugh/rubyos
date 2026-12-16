# Checkers (English Draughts): a local two-player game or against the computer.
#
# The rule machine and search below are ported from ldlt-checkers in
# jpeckenpaugh/ldlt-games at commit b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-checkers
# Copyright (c) 2026 Jarad Peckenpaugh.
#
# MIT License
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# The rules keep the 32 playable-square indices and know nothing about drawing,
# input or the clock. The App below converts indices to 8x8 coordinates at the
# UI boundary. The opponent uses the reference Easy preset (2-ply alpha-beta
# with the reference xorshift tie-break/jitter) and cooperatively yields the
# desktop task every few search nodes.

class CheckersMove
  attr_reader :from, :to, :is_jump, :captured

  def initialize(from, to, is_jump, captured)
    @from = from
    @to = to
    @is_jump = is_jump
    @captured = captured
  end

  def jump? = @is_jump

  def ==(other)
    other.is_a?(CheckersMove) && other.from == @from && other.to == @to &&
      other.is_jump == @is_jump && other.captured == @captured
  end

  NONE = new(0, 0, false, 255)
end

class CheckersUndoRecord
  attr_reader :prev_piece, :captured_piece, :crowned

  def initialize(prev_piece, captured_piece, crowned)
    @prev_piece = prev_piece
    @captured_piece = captured_piece
    @crowned = crowned
  end
end

class CheckersApplyResult
  attr_reader :valid, :is_jump, :crowned, :can_continue_jump, :turn_complete

  def initialize(valid, is_jump, crowned, can_continue_jump, turn_complete)
    @valid = valid
    @is_jump = is_jump
    @crowned = crowned
    @can_continue_jump = can_continue_jump
    @turn_complete = turn_complete
  end

  def valid? = @valid
end

class CheckersTurnRecord
  attr_reader :hops
  attr_accessor :hop_len, :is_jump

  def initialize
    @hops = Array.new(8, 0)
    @hop_len = 0
    @is_jump = false
  end

  def path = @hops[0, @hop_len]
end

# Pure English Draughts state: board, side to move, forced continuation,
# no-progress counter, move count and outcome.
class CheckersState
  EMPTY = 0
  RED_MAN = 1
  RED_KING = 2
  BLACK_MAN = -1
  BLACK_KING = -2

  PLAYER_RED = 1
  PLAYER_BLACK = -1

  DRAW_RULE_HALF_MOVES = 80

  WEIGHT_MAN = 100
  WEIGHT_KING = 180
  BONUS_BACK_RANK = 15
  BONUS_CENTER = 10
  BONUS_ADVANCED_RANK = 5
  PENALTY_EDGE = 8
  CENTER_SQUARES = [9, 10, 13, 14, 17, 18, 21, 22].freeze

  attr_accessor :board, :turn, :must_continue_from, :half_moves_no_progress, :move_count, :winner

  def initialize
    reset
  end

  def reset
    @board = Array.new(32, EMPTY)
    i = 0
    while i < 12
      @board[i] = BLACK_MAN
      i += 1
    end
    j = 20
    while j < 32
      @board[j] = RED_MAN
      j += 1
    end
    @turn = PLAYER_RED
    @must_continue_from = nil
    @half_moves_no_progress = 0
    @move_count = 0
    @winner = 0
  end

  def copy
    other = CheckersState.new
    other.board = @board.dup
    other.turn = @turn
    other.must_continue_from = @must_continue_from
    other.half_moves_no_progress = @half_moves_no_progress
    other.move_count = @move_count
    other.winner = @winner
    other
  end

  def piece_counts
    red = 0
    black = 0
    i = 0
    while i < 32
      piece = @board[i]
      if CheckersState.red?(piece)
        red += 1
      elsif CheckersState.black?(piece)
        black += 1
      end
      i += 1
    end
    [red, black]
  end

  def king_counts
    red = 0
    black = 0
    i = 0
    while i < 32
      piece = @board[i]
      red += 1 if piece == RED_KING
      black += 1 if piece == BLACK_KING
      i += 1
    end
    [red, black]
  end

  def state_hash
    h = 0x811C9DC5
    i = 0
    while i < 32
      h ^= @board[i] & 0xFF
      h = (h * 0x01000193) & 0xFFFFFFFF
      i += 1
    end
    h ^= @turn & 0xFF
    h = (h * 0x01000193) & 0xFFFFFFFF
    h ^= @must_continue_from.nil? ? 0xFF : @must_continue_from
    h = (h * 0x01000193) & 0xFFFFFFFF
    h ^= @winner & 0xFF
    (h * 0x01000193) & 0xFFFFFFFF
  end

  def legal_moves
    CheckersState.legal_moves_for(@board, @turn, @must_continue_from)
  end

  # Applies one legal hop (from -> to) and returns a CheckersApplyResult.
  def apply_hop(from, to)
    invalid = CheckersApplyResult.new(false, false, false, false, false)
    return invalid if @winner != 0

    legal = legal_moves
    chosen = nil
    i = 0
    while i < legal.size
      mv = legal[i]
      if mv.from == from && mv.to == to
        chosen = mv
        break
      end
      i += 1
    end
    return invalid if chosen.nil?

    prev_piece = @board[chosen.from]
    is_man_advance = prev_piece.abs == RED_MAN
    record = CheckersState.apply_move_in_place(@board, chosen)

    can_continue = false
    if chosen.is_jump && !record.crowned
      further = CheckersState.piece_jumps(@board, chosen.to, @turn)
      can_continue = !further.empty?
    end

    if can_continue
      @must_continue_from = chosen.to
    else
      @must_continue_from = nil
      @move_count = (@move_count + 1) & 0xFFFFFFFF
      @half_moves_no_progress = if chosen.is_jump || is_man_advance
                                  0
                                else
                                  [@half_moves_no_progress + 1, 65_535].min
                                end
      @turn = -@turn
      @winner = CheckersState.game_over(@board, @turn, @half_moves_no_progress)
    end

    CheckersApplyResult.new(true, chosen.is_jump, record.crowned, can_continue, !can_continue)
  end

  # ---- pure rule helpers ----

  def self.red?(piece) = piece > EMPTY
  def self.black?(piece) = piece < EMPTY
  def self.king?(piece) = piece.abs == RED_KING

  def self.player_piece?(piece, player)
    player == PLAYER_RED ? red?(piece) : black?(piece)
  end

  def self.opponent_piece?(piece, player)
    player == PLAYER_RED ? black?(piece) : red?(piece)
  end

  def self.dark_square?(row, col)
    row.between?(0, 7) && col.between?(0, 7) && (row + col).odd?
  end

  def self.index_to_coord(index)
    idx = index & 31
    row = idx / 4
    col = row.even? ? ((idx % 4) * 2) + 1 : (idx % 4) * 2
    [row, col]
  end

  def self.coord_to_index(row, col)
    return nil unless dark_square?(row, col)

    (row * 4) + (col / 2)
  end

  def self.index_to_notation(index) = (index & 31) + 1

  def self.notation_to_index(notation)
    notation < 1 || notation > 32 ? nil : notation - 1
  end

  def self.center_square?(square)
    CENTER_SQUARES.include?(square)
  end

  def self.edge_square?(square)
    _, col = index_to_coord(square)
    col < 1 || col > 6
  end

  def self.piece_jumps(board, from_index, player)
    out = []
    return out if from_index < 0 || from_index >= 32

    piece = board[from_index]
    return out if piece == EMPTY || !player_piece?(piece, player)

    row, col = index_to_coord(from_index)
    can_up = piece == RED_MAN || king?(piece)
    can_down = piece == BLACK_MAN || king?(piece)
    append_jump(board, out, from_index, player, row - 1, col - 1, row - 2, col - 2) if can_up
    append_jump(board, out, from_index, player, row - 1, col + 1, row - 2, col + 2) if can_up
    append_jump(board, out, from_index, player, row + 1, col - 1, row + 2, col - 2) if can_down
    append_jump(board, out, from_index, player, row + 1, col + 1, row + 2, col + 2) if can_down
    out
  end

  def self.append_jump(board, out, from_index, player, over_row, over_col, to_row, to_col)
    over = coord_to_index(over_row, over_col)
    to = coord_to_index(to_row, to_col)
    return if over.nil? || to.nil?
    return unless board[to] == EMPTY && opponent_piece?(board[over], player)

    out << CheckersMove.new(from_index, to, true, over)
  end

  def self.piece_steps(board, from_index, player)
    out = []
    return out if from_index < 0 || from_index >= 32

    piece = board[from_index]
    return out if piece == EMPTY || !player_piece?(piece, player)

    row, col = index_to_coord(from_index)
    can_up = piece == RED_MAN || king?(piece)
    can_down = piece == BLACK_MAN || king?(piece)
    append_step(board, out, from_index, row - 1, col - 1) if can_up
    append_step(board, out, from_index, row - 1, col + 1) if can_up
    append_step(board, out, from_index, row + 1, col - 1) if can_down
    append_step(board, out, from_index, row + 1, col + 1) if can_down
    out
  end

  def self.append_step(board, out, from_index, to_row, to_col)
    to = coord_to_index(to_row, to_col)
    return if to.nil? || board[to] != EMPTY

    out << CheckersMove.new(from_index, to, false, 255)
  end

  def self.legal_moves_for(board, player, required_piece)
    return piece_jumps(board, required_piece, player) if required_piece

    all_jumps = []
    sq = 0
    while sq < 32
      if player_piece?(board[sq], player)
        jumps = piece_jumps(board, sq, player)
        jumps.each { |mv| all_jumps << mv }
      end
      sq += 1
    end
    return all_jumps unless all_jumps.empty?

    all_steps = []
    sq = 0
    while sq < 32
      if player_piece?(board[sq], player)
        steps = piece_steps(board, sq, player)
        steps.each { |mv| all_steps << mv }
      end
      sq += 1
    end
    all_steps
  end

  def self.apply_move_in_place(board, move)
    prev_piece = board[move.from]
    board[move.from] = EMPTY
    captured_piece = EMPTY
    if move.is_jump && move.captured < 32
      captured_piece = board[move.captured]
      board[move.captured] = EMPTY
    end
    crowned = false
    final_piece = prev_piece
    if prev_piece == RED_MAN && move.to <= 3
      final_piece = RED_KING
      crowned = true
    elsif prev_piece == BLACK_MAN && move.to >= 28
      final_piece = BLACK_KING
      crowned = true
    end
    board[move.to] = final_piece
    CheckersUndoRecord.new(prev_piece, captured_piece, crowned)
  end

  def self.undo_move_in_place(board, move, record)
    board[move.to] = EMPTY
    board[move.from] = record.prev_piece
    board[move.captured] = record.captured_piece if move.is_jump && move.captured < 32
  end

  # 0 ongoing, 1 Red wins, 2 Black wins, 3 Draw.
  def self.game_over(board, current_player, half_moves_no_progress)
    return 3 if half_moves_no_progress >= DRAW_RULE_HALF_MOVES

    red_count = 0
    black_count = 0
    board.each do |piece|
      red_count += 1 if red?(piece)
      black_count += 1 if black?(piece)
    end
    return 2 if red_count == 0
    return 1 if black_count == 0
    return (current_player == PLAYER_RED ? 2 : 1) if legal_moves_for(board, current_player, nil).empty?

    0
  end

  def self.evaluate_board(board, player)
    red_score = 0
    black_score = 0
    square = 0
    while square < 32
      piece = board[square]
      if red?(piece)
        red_score += red_piece_score(piece, square)
      elsif black?(piece)
        black_score += black_piece_score(piece, square)
      end
      square += 1
    end
    player == PLAYER_RED ? red_score - black_score : black_score - red_score
  end

  def self.red_piece_score(piece, square)
    row, = index_to_coord(square)
    if piece == RED_MAN
      score = WEIGHT_MAN + ((7 - row) * BONUS_ADVANCED_RANK)
      score += BONUS_BACK_RANK if row == 7
    else
      score = WEIGHT_KING
    end
    score += BONUS_CENTER if center_square?(square)
    score -= PENALTY_EDGE if edge_square?(square) && piece == RED_MAN
    score
  end

  def self.black_piece_score(piece, square)
    row, = index_to_coord(square)
    if piece == BLACK_MAN
      score = WEIGHT_MAN + (row * BONUS_ADVANCED_RANK)
      score += BONUS_BACK_RANK if row == 0
    else
      score = WEIGHT_KING
    end
    score += BONUS_CENTER if center_square?(square)
    score -= PENALTY_EDGE if edge_square?(square) && piece == BLACK_MAN
    score
  end

  def self.move_order_score(move)
    center = center_square?(move.to) ? 10 : 0
    edge = edge_square?(move.to) ? 5 : 0
    center - edge
  end

  # Stable insertion sort of non-jump moves, best destination first.
  def self.order_step_moves(moves)
    return if moves.size <= 1 || moves[0].is_jump

    i = 1
    while i < moves.size
      key = moves[i]
      key_score = move_order_score(key)
      j = i
      while j > 0 && move_order_score(moves[j - 1]) < key_score
        moves[j] = moves[j - 1]
        j -= 1
      end
      moves[j] = key
      i += 1
    end
  end
end

module CheckersAI
  EASY = 0
  MEDIUM = 1
  HARD = 2

  DEPTHS = [2, 4, 6].freeze
  MIN_SCORE = -1_073_741_824
  MAX_SCORE = 1_073_741_823

  def self.depth(difficulty) = DEPTHS[difficulty]
  def self.quiescence?(difficulty) = difficulty == HARD
  def self.max_q_ply(_difficulty) = 2

  def self.label(difficulty)
    case difficulty
    when EASY then 'Easy (2-ply)'
    when MEDIUM then 'Medium (4-ply)'
    else 'Hard (6-ply)'
    end
  end

  def self.select_best_move(state, difficulty, rng_seed)
    CheckersSearch.new.select_best_move(state, difficulty, rng_seed)
  end

  def self.select_full_ai_turn(state, difficulty)
    CheckersSearch.new.select_full_ai_turn(state, difficulty)
  end
end

# Raised inside a search task when the app cancels it (new game, mode change
# or close).
class CheckersSearchCancelled < StandardError; end

# Lets the cooperative search task hand the CPU back to the desktop every few
# visited nodes and stop promptly when cancelled.
class CheckersSearchTicker
  attr_reader :nodes

  def initialize(interval = 16)
    @interval = interval
    @nodes = 0
    @cancelled = false
  end

  def cancel = @cancelled = true
  def cancelled? = @cancelled

  def step
    @nodes += 1
    raise CheckersSearchCancelled if @cancelled
    return unless (@nodes % @interval) == 0

    Fiber.yield
    raise CheckersSearchCancelled if @cancelled
  end
end

# Port of ldlt-checkers evaluate_board, quiescence_search, minimax and
# select_best_move. A ticker is optional: nil runs straight through (tests),
# while the app passes a ticker so a computer turn yields across frames.
class CheckersSearch
  def initialize(ticker = nil)
    @ticker = ticker
  end

  def check_work
    @ticker&.step
  end

  def quiescence_search(board, alpha, beta, player, current_turn_player, remaining_q_depth, required_piece)
    check_work
    sign = current_turn_player == player ? 1 : -1
    stand_pat = CheckersState.evaluate_board(board, player) * sign
    return beta if stand_pat >= beta

    alpha = stand_pat if alpha < stand_pat
    return stand_pat if remaining_q_depth <= 0

    moves = CheckersState.legal_moves_for(board, current_turn_player, required_piece)
    return stand_pat if moves.empty? || !moves[0].is_jump

    i = 0
    while i < moves.size
      mv = moves[i]
      record = CheckersState.apply_move_in_place(board, mv)
      next_player = -current_turn_player
      required = continuation_piece(board, mv, record, current_turn_player, false)
      if required
        next_player = current_turn_player
        score = quiescence_search(board, alpha, beta, player, next_player, remaining_q_depth, required)
      else
        score = -quiescence_search(board, -beta, -alpha, player, next_player, remaining_q_depth - 1, nil)
      end
      CheckersState.undo_move_in_place(board, mv, record)
      return beta if score >= beta

      alpha = score if score > alpha
      i += 1
    end
    alpha
  end

  def continuation_piece(board, move, record, player, jump_only)
    return nil if jump_only && !move.is_jump
    return nil if record.crowned

    further = CheckersState.piece_jumps(board, move.to, player)
    further.empty? ? nil : move.to
  end

  def minimax(board, depth, alpha, beta, player, current_turn_player, ply, required_piece, use_quiescence,
              max_q_depth)
    check_work
    moves = CheckersState.legal_moves_for(board, current_turn_player, required_piece)
    if moves.empty?
      loss_score = -100_000 + ply
      return current_turn_player == player ? loss_score : -loss_score
    end

    if depth <= 0
      if use_quiescence && moves[0].is_jump
        return quiescence_search(board, alpha, beta, player, current_turn_player, max_q_depth, required_piece)
      end

      eval_score = CheckersState.evaluate_board(board, player)
      return current_turn_player == player ? eval_score : -eval_score
    end

    CheckersState.order_step_moves(moves)
    is_maximizing = current_turn_player == player
    best_score = is_maximizing ? CheckersAI::MIN_SCORE : CheckersAI::MAX_SCORE
    i = 0
    while i < moves.size
      move = moves[i]
      record = CheckersState.apply_move_in_place(board, move)
      required = continuation_piece(board, move, record, current_turn_player, true)
      score = if required
                minimax(board, depth, alpha, beta, player, current_turn_player, ply + 1, required,
                        use_quiescence, max_q_depth)
              else
                minimax(board, depth - 1, alpha, beta, player, -current_turn_player, ply + 1, nil,
                        use_quiescence, max_q_depth)
              end
      CheckersState.undo_move_in_place(board, move, record)
      if is_maximizing
        best_score = score if score > best_score
        alpha = best_score if best_score > alpha
      else
        best_score = score if score < best_score
        beta = best_score if best_score < beta
      end
      break if beta <= alpha

      i += 1
    end
    best_score
  end

  def select_best_move(state, difficulty, rng_seed)
    player = state.turn
    legal = CheckersState.legal_moves_for(state.board, player, state.must_continue_from)
    return nil if legal.empty?
    return legal[0] if legal.size == 1

    CheckersState.order_step_moves(legal)
    depth = CheckersAI.depth(difficulty)
    use_q = CheckersAI.quiescence?(difficulty)
    max_q = CheckersAI.max_q_ply(difficulty)
    board = state.board.dup
    best_move = legal[0]
    best_score = CheckersAI::MIN_SCORE
    alpha = CheckersAI::MIN_SCORE
    beta = CheckersAI::MAX_SCORE
    rng = rng_seed == 0 ? ((state.state_hash ^ 0x9E3779B9) & 0xFFFFFFFF) : (rng_seed & 0xFFFFFFFF)
    i = 0
    while i < legal.size
      move = legal[i]
      record = CheckersState.apply_move_in_place(board, move)
      required = continuation_piece(board, move, record, player, true)
      score = if required
                minimax(board, depth, alpha, beta, player, player, 1, required, use_q, max_q)
              else
                minimax(board, depth - 1, alpha, beta, player, -player, 1, nil, use_q, max_q)
              end
      CheckersState.undo_move_in_place(board, move, record)
      rng = xorshift32(rng)
      adjusted = score + jitter(difficulty, rng)
      if adjusted > best_score
        best_score = adjusted
        best_move = move
      end
      alpha = best_score if best_score > alpha
      i += 1
    end
    best_move
  end

  def jitter(difficulty, rng)
    difficulty == CheckersAI::EASY ? (rng % 13) - 6 : 0
  end

  def xorshift32(rng)
    rng = (rng ^ ((rng << 13) & 0xFFFFFFFF)) & 0xFFFFFFFF
    rng = (rng ^ (rng >> 17)) & 0xFFFFFFFF
    (rng ^ ((rng << 5) & 0xFFFFFFFF)) & 0xFFFFFFFF
  end

  def select_full_ai_turn(state, difficulty)
    record = CheckersTurnRecord.new
    return record if state.winner != 0

    starting_player = state.turn
    step_idx = 0
    while state.winner == 0 && state.turn == starting_player && step_idx < 7
      seed = (state.state_hash + step_idx) & 0xFFFFFFFF
      mv = select_best_move(state, difficulty, seed)
      break if mv.nil?

      if step_idx == 0
        record.hops[0] = mv.from
        record.hops[1] = mv.to
        record.hop_len = 2
        record.is_jump = mv.is_jump
      elsif record.hop_len < record.hops.size
        record.hops[record.hop_len] = mv.to
        record.hop_len += 1
      end

      result = state.apply_hop(mv.from, mv.to)
      step_idx += 1
      break if !result.valid || result.turn_complete
    end
    record
  end
end

class Checkers < App
  MODE_TWO_PLAYERS = 0
  MODE_COMPUTER = 1

  HUMAN_PLAYER = CheckersState::PLAYER_RED
  COMPUTER_PLAYER = CheckersState::PLAYER_BLACK
  DIFFICULTY = CheckersAI::EASY
  SEARCH_SLICE_NODES = 16

  NEW_BUTTON = 0
  TWO_BUTTON = 1
  COMPUTER_BUTTON = 2
  BUTTON_LABELS = ['New Game', '2 Players', 'Computer'].freeze
  COMPACT_LABELS = %w[New 2P CPU].freeze

  RED_RIM = 0xFFFF6B95
  RED_DISC = Theme::ACCENT
  BLACK_RIM = 0xFF9AA0B8
  BLACK_DISC = 0xFF3A3D50

  attr_reader :game, :mode, :selected, :cursor, :message

  def title = 'Checkers'
  def icon_glyph = '●'
  def icon_color = 0xFFB45309
  def initial_size = [480, 580]

  def initialize
    super
    @mode = MODE_COMPUTER
    @game = CheckersState.new
    @selected = -1
    @cursor = 20
    @hot_square = -1
    @hot_button = -1
    @message = ''
    @generation = 0
    @searching = false
    @search_ticker = nil
    @search_pid = 0
    @closed = false
  end

  def searching? = @searching
  def over? = @game.winner != 0
  def computer_mode? = @mode == MODE_COMPUTER

  def human_turn?
    return false if over?
    return true unless computer_mode?

    @game.turn == HUMAN_PLAYER
  end

  def computer_turn?
    !over? && computer_mode? && @game.turn == COMPUTER_PLAYER
  end

  # ---- actions ----

  def new_game
    cancel_search
    @generation += 1
    @game = CheckersState.new
    @selected = -1
    @cursor = 20
    @message = ''
    invalidate
  end

  def choose_mode(mode)
    return if @mode == mode

    cancel_search
    @generation += 1
    @mode = mode
    @game = CheckersState.new
    @selected = -1
    @cursor = 20
    @message = ''
    invalidate
  end

  def clear_selection
    return if @game.must_continue_from

    @selected = -1
    @message = ''
    invalidate
  end

  def handle_cell(square)
    return if square < 0

    @cursor = square
    unless human_turn?
      @message = over? ? '' : 'Wait for the computer.'
      invalidate
      return
    end

    forced = @game.must_continue_from
    if forced
      if square != forced && legal_move?(forced, square)
        play_human_hop(forced, square)
      elsif square != forced
        @selected = forced
        @message = 'Continue the jump with the selected piece.'
        invalidate
      else
        @selected = forced
        @message = ''
        invalidate
      end
      return
    end

    if @selected >= 0 && legal_move?(@selected, square)
      play_human_hop(@selected, square)
    elsif own_piece?(square)
      toggle_piece(square)
    else
      @message = @selected >= 0 ? 'Choose a highlighted destination.' : ''
      invalidate
    end
  end

  def toggle_piece(square)
    if @selected == square
      @selected = -1
      @message = ''
      invalidate
      return
    end

    if moves_from(square).empty?
      @message = capture_required? ? 'A capture is required.' : 'That piece cannot move.'
      invalidate
      return
    end

    @selected = square
    @message = ''
    invalidate
  end

  def play_human_hop(from, to)
    result = @game.apply_hop(from, to)
    unless result.valid
      @message = 'That move is not legal.'
      invalidate
      return nil
    end

    @message = ''
    @cursor = to
    if result.can_continue_jump
      @selected = @game.must_continue_from
    else
      @selected = -1
      start_computer_turn if computer_turn?
    end
    invalidate
    result
  end

  def own_piece?(square)
    CheckersState.player_piece?(@game.board[square], @game.turn)
  end

  def legal_move?(from, to)
    @game.legal_moves.any? { |mv| mv.from == from && mv.to == to }
  end

  def moves_from(square)
    moves = []
    @game.legal_moves.each { |mv| moves << mv if mv.from == square }
    moves
  end

  def legal_destinations(square)
    destinations = []
    return destinations if square < 0

    @game.legal_moves.each { |mv| destinations << mv.to if mv.from == square }
    destinations
  end

  def capture_required?
    return false if over?

    @game.legal_moves.any?(&:is_jump)
  end

  # ---- computer turn ----

  def start_computer_turn
    return unless computer_turn?

    cancel_search
    @selected = -1
    @searching = true
    @message = ''
    token = @generation
    copy = @game.copy
    scheduler = RubyOS.sched
    if scheduler
      ticker = CheckersSearchTicker.new(SEARCH_SLICE_NODES)
      @search_ticker = ticker
      @search_pid = scheduler.spawn('checkers ai') { run_computer_search(copy, ticker, token) }
    else
      record = CheckersSearch.new.select_full_ai_turn(copy, DIFFICULTY)
      finish_computer_turn(record, copy, token)
    end
    invalidate
  end

  def run_computer_search(copy, ticker, token)
    record = CheckersSearch.new(ticker).select_full_ai_turn(copy, DIFFICULTY)
    finish_computer_turn(record, copy, token)
  rescue CheckersSearchCancelled
    @searching = false if token == @generation
  end

  def finish_computer_turn(record, copy, token)
    return if @closed || token != @generation

    @search_ticker = nil
    @search_pid = 0
    @searching = false
    @game = copy
    @selected = -1
    @message = ''
    @cursor = record.hops[record.hop_len - 1] if record.hop_len > 1
    invalidate
  end

  def cancel_search
    @search_ticker&.cancel
    @search_ticker = nil
    if @search_pid > 0
      RubyOS.sched&.kill(@search_pid)
      @search_pid = 0
    end
    @searching = false
  end

  # ---- events ----

  def closed
    @closed = true
    @generation += 1
    cancel_search
  end

  def resized(_width, _height)
    invalidate
  end

  def key(event)
    case event.name
    when 'left' then move_cursor(0, -2)
    when 'right' then move_cursor(0, 2)
    when 'up' then move_cursor(-1, 0)
    when 'down' then move_cursor(1, 0)
    when 'enter', 'space' then handle_cell(@cursor)
    when 'esc' then clear_selection
    when 'n' then new_game
    when 'm' then choose_mode(computer_mode? ? MODE_TWO_PLAYERS : MODE_COMPUTER)
    end
  end

  def move_cursor(row_delta, col_delta)
    row, col = CheckersState.index_to_coord(@cursor)
    if row_delta == 0
      col += col_delta
      return if col < 0 || col > 7
    else
      row += row_delta
      return if row < 0 || row > 7

      col = col > 0 ? col - 1 : col + 1
    end
    index = CheckersState.coord_to_index(row, col)
    return if index.nil?

    @cursor = index
    @message = ''
    invalidate
  end

  def mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    square = square_at(event.x, event.y)
    button = button_at(event.x, event.y)
    case event.kind
    when 'move' then hover(square, button)
    when 'down' then press(square, button)
    end
  end

  def clear_hover
    return if @hot_square < 0 && @hot_button < 0

    @hot_square = -1
    @hot_button = -1
    invalidate
  end

  def hover(square, button)
    return if square == @hot_square && button == @hot_button

    @hot_square = square
    @hot_button = button
    invalidate
  end

  def press(square, button)
    if button == NEW_BUTTON
      new_game
    elsif button == TWO_BUTTON
      choose_mode(MODE_TWO_PLAYERS)
    elsif button == COMPUTER_BUTTON
      choose_mode(MODE_COMPUTER)
    elsif square >= 0
      handle_cell(square)
    end
  end

  # ---- geometry ----

  def compact? = height < 360 || width < 360
  def margin = width < 280 ? 8 : 16
  def header_h = compact? ? 30 : 68
  def footer_h = compact? ? 40 : 80

  def board_side
    across = width - (2 * margin)
    down = height - header_h - footer_h - 8
    side = [across, down].min
    side < 16 ? 16 : side
  end

  def cell_size
    side = board_side / 8
    side < 1 ? 1 : side
  end

  def grid_side = cell_size * 8
  def grid_left = (width - grid_side) / 2
  def grid_top = header_h + [(height - header_h - footer_h - grid_side) / 2, 0].max

  def cell_center(square)
    row, col = CheckersState.index_to_coord(square)
    x = grid_left + (col * cell_size)
    y = grid_top + (row * cell_size)
    [x, y]
  end

  def square_at(x, y)
    return -1 unless x >= grid_left && y >= grid_top && x < grid_left + grid_side && y < grid_top + grid_side

    col = (x - grid_left) / cell_size
    row = (y - grid_top) / cell_size
    index = CheckersState.coord_to_index(row, col)
    index.nil? ? -1 : index
  end

  def button_h = compact? ? 24 : 32
  def button_gap = compact? ? 4 : 8

  def button_w
    room = width - (2 * margin)
    w = (room - (button_gap * 2)) / 3
    w < 1 ? 1 : w
  end

  def button_x(index)
    total = (button_w * 3) + (button_gap * 2)
    left = (width - total) / 2
    left + (index * (button_w + button_gap))
  end

  def button_y = height - footer_h + (compact? ? 5 : 10)
  def button_rect(index) = [button_x(index), button_y, button_w, button_h]

  def button_at(x, y)
    index = 0
    while index < 3
      return index if UI.inside?(button_rect(index), x, y)

      index += 1
    end
    -1
  end

  # ---- drawing ----

  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_board(canvas)
    draw_footer(canvas)
  end

  def status_text
    return result_text if over?
    return @message unless @message.empty?
    return 'Computer is thinking…' if @searching
    return 'Continue the jump with the selected piece.' if @game.must_continue_from
    return 'A capture is required.' if capture_required?

    "#{turn_name(@game.turn)} to move"
  end

  def result_text
    case @game.winner
    when CheckersState::PLAYER_RED then 'Red wins!'
    when CheckersState::PLAYER_BLACK then 'Black wins!'
    else 'Draw — 80 moves without progress.'
    end
  end

  def turn_name(player)
    return player == HUMAN_PLAYER ? 'Red' : 'Black' unless computer_mode?

    player == HUMAN_PLAYER ? 'Red (you)' : 'Black (computer)'
  end

  def status_color
    return Theme::GREEN if over? && @game.winner == CheckersState::PLAYER_RED
    return Theme::ORANGE if over? && @game.winner == CheckersState::PLAYER_BLACK
    return Theme::DIM if over?
    return Theme::YELLOW unless @message.empty?
    return Theme::YELLOW if @game.must_continue_from || capture_required?

    Theme::TEXT
  end

  def mode_text
    return 'Two players' unless computer_mode?

    "Computer (#{CheckersAI.label(DIFFICULTY)})"
  end

  def draw_header(canvas)
    room = width - (2 * margin)
    if compact?
      draw_centered_fit(canvas, 7, status_text, status_color, Gfx::UI, room)
    else
      draw_centered_fit(canvas, 10, status_text, status_color, Gfx::TITLE, room)
      red, black = @game.piece_counts
      sub = "Red #{red}  •  Black #{black}  •  #{mode_text}"
      draw_centered_fit(canvas, 42, sub, Theme::DIM, Gfx::SMALL, room)
    end
  end

  def draw_centered_fit(canvas, y, text, color, font, room)
    fitted = UI.ellipsis(canvas, text, room, font)
    w = canvas.text_w(fitted, font)
    canvas.text((width - w) / 2, y, fitted, color, font)
  end

  def draw_board(canvas)
    background = [grid_left - 3, grid_top - 3, grid_side + 6, grid_side + 6]
    canvas.rrect(background[0], background[1], background[2], background[3], 10, Theme::FIELD)
    canvas.rrect_line(background[0], background[1], background[2], background[3], 10, Theme::BORDER)

    destinations = @selected >= 0 ? legal_destinations(@selected) : []
    square = 0
    while square < 32
      draw_square(canvas, square, destinations)
      square += 1
    end
    return unless @selected >= 0 && !destinations.empty?

    destinations.each { |dest| draw_destination_hint(canvas, dest) }
  end

  def draw_square(canvas, square, destinations)
    x, y = cell_center(square)
    color = Theme::PANEL
    color = Gfx.mix(color, Theme::BLUE, 0.25) if square == @selected
    if destinations.include?(square)
      color = Gfx.mix(color, Theme::GREEN, square == @hot_square ? 0.55 : 0.35)
    elsif square == @hot_square && selectable_square?(square)
      color = Gfx.mix(color, 0xFFFFFFFF, 0.10)
    end
    canvas.fill(x, y, cell_size, cell_size, color)
    return unless cell_size >= 6

    draw_piece(canvas, square, x, y)
    draw_cursor_ring(canvas, x, y) if square == @cursor && !over? && cell_size > 10
  end

  def selectable_square?(square)
    CheckersState.player_piece?(@game.board[square], @game.turn) && !moves_from(square).empty?
  end

  def draw_piece(canvas, square, x, y)
    piece = @game.board[square]
    return if piece == CheckersState::EMPTY

    cx = x + (cell_size / 2)
    cy = y + (cell_size / 2)
    radius = [(cell_size * 36) / 100, 2].max
    if square == @selected
      ring = [(cell_size / 12), 2].max
      canvas.circle(cx, cy, radius + ring, Theme::BLUE)
    end
    if CheckersState.red?(piece)
      canvas.circle(cx, cy, radius, RED_RIM)
      canvas.circle(cx, cy, [radius - 2, 1].max, RED_DISC)
    else
      canvas.circle(cx, cy, radius, BLACK_RIM)
      canvas.circle(cx, cy, [radius - 2, 1].max, BLACK_DISC)
    end
    draw_king_mark(canvas, x, y, cx, cy) if CheckersState.king?(piece)
  end

  def draw_king_mark(canvas, x, y, cx, cy)
    if cell_size < 14
      canvas.circle(cx, cy, [cell_size / 8, 1].max, Theme::YELLOW)
    else
      font = if cell_size >= 38
               Gfx::TITLE
             elsif cell_size >= 22
               Gfx::BOLD
             else
               Gfx::SMALL
             end
      canvas.text_center(x, y, cell_size, cell_size, '★', Theme::YELLOW, font)
    end
  end

  def draw_cursor_ring(canvas, x, y)
    radius = [cell_size / 6, 2].max
    UI.focus_ring(canvas, x + 1, y + 1, cell_size - 2, cell_size - 2, radius)
  end

  def draw_destination_hint(canvas, square)
    return if cell_size < 6

    x, y = cell_center(square)
    cx = x + (cell_size / 2)
    cy = y + (cell_size / 2)
    radius = [(cell_size / 9), 2].max
    canvas.circle(cx, cy, radius, Theme::GREEN)
  end

  def draw_footer(canvas)
    labels = compact? ? COMPACT_LABELS : BUTTON_LABELS
    labels.each_with_index do |label, index|
      x, y, w, h = button_rect(index)
      primary = button_primary?(index)
      canvas.button(x, y, w, h, label, hot: @hot_button == index, primary: primary)
    end
    draw_hint(canvas) unless compact?
  end

  def button_primary?(index)
    return over? if index == NEW_BUTTON
    return @mode == MODE_TWO_PLAYERS if index == TWO_BUTTON

    @mode == MODE_COMPUTER
  end

  def draw_hint(canvas)
    hint = 'Arrows move  •  Enter select/move  •  N new game  •  M mode  •  Esc clear'
    room = width - (2 * margin)
    fitted = UI.ellipsis(canvas, hint, room, Gfx::SMALL)
    w = canvas.text_w(fitted, Gfx::SMALL)
    canvas.text((width - w) / 2, height - 22, fitted, Theme::DIM, Gfx::SMALL)
  end
end
