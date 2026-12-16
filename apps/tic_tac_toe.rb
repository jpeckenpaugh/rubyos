# Tic-Tac-Toe: a local two-player, best-of-three match.
#
# The rule machine below is ported from ldlt-ttt 0.1.3 (crate lodolite-ttt)
# in jpeckenpaugh/ldlt-games at commit b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-ttt
# Copyright (c) 2026 Jarad Peckenpaugh. MIT License; see that crate's LICENSE.
# The rules own the board, turn, legal moves, transitions and outcomes and do
# not know about drawing or input. The App below only presents those states.

# One 3x3 round. Squares are numbered row by row, 0..8.
class TicTacToeRound
  EMPTY = 0
  X = 1
  O = 2

  IN_PROGRESS = 0
  X_WINS = 1
  O_WINS = 2
  DRAW = 3

  BOARD_LEN = 9
  WIN_LINES = [[0, 1, 2], [3, 4, 5], [6, 7, 8],
               [0, 3, 6], [1, 4, 7], [2, 5, 8],
               [0, 4, 8], [2, 4, 6]].freeze

  ROUND_OVER = 'round_over'.freeze
  OUT_OF_RANGE = 'out_of_range'.freeze
  OCCUPIED = 'occupied'.freeze

  attr_reader :board, :turn, :status, :ply, :winning_line

  def initialize(first = X)
    reset
    @turn = first
  end

  def over? = @status != IN_PROGRESS
  def other(mark) = mark == X ? O : X

  def cell(square)
    square >= 0 && square < BOARD_LEN ? @board[square] : nil
  end

  def legal?(square)
    !over? && square >= 0 && square < BOARD_LEN && @board[square] == EMPTY
  end

  def legal_squares
    squares = []
    BOARD_LEN.times { |square| squares << square if legal?(square) }
    squares
  end

  # Bit i is set when square i is legal.
  def legal_mask
    mask = 0
    BOARD_LEN.times { |square| mask |= 1 << square if legal?(square) }
    mask
  end

  # Places the active mark. Returns nil on success, or a rejection string
  # without changing the round.
  def place(square)
    return ROUND_OVER if over?
    return OUT_OF_RANGE if square < 0 || square >= BOARD_LEN
    return OCCUPIED if @board[square] != EMPTY

    @board[square] = @turn
    @ply += 1
    line = find_win(@turn)
    if line
      @winning_line = line
      @status = @turn == X ? X_WINS : O_WINS
    elsif @ply == BOARD_LEN
      @status = DRAW
    else
      @turn = other(@turn)
    end
    nil
  end

  def reset
    @board = Array.new(BOARD_LEN, EMPTY)
    @turn = X
    @status = IN_PROGRESS
    @ply = 0
    @winning_line = nil
  end

  def status_name
    case @status
    when IN_PROGRESS then 'in_progress'
    when X_WINS then 'x_wins'
    when O_WINS then 'o_wins'
    else 'draw'
    end
  end

  private

  def find_win(mark)
    index = 0
    while index < WIN_LINES.size
      line = WIN_LINES[index]
      return line if complete_line?(line, mark)

      index += 1
    end
    nil
  end

  def complete_line?(line, mark)
    @board[line[0]] == mark && @board[line[1]] == mark && @board[line[2]] == mark
  end
end

# A best-of-N match: rounds alternates the opening mark, and a player clinches
# as soon as the opponent cannot catch up.
class TicTacToeGame
  MIN_ROUNDS = 1
  MAX_ROUNDS = 10
  DEFAULT_ROUNDS = 3

  IN_PROGRESS = TicTacToeRound::IN_PROGRESS
  X_WINS = TicTacToeRound::X_WINS
  O_WINS = TicTacToeRound::O_WINS
  DRAW = TicTacToeRound::DRAW

  MATCH_OVER = 'match_over'.freeze
  ROUND_OVER = 'round_over'.freeze
  ROUND_IN_PROGRESS = 'round_in_progress'.freeze
  ROUNDS_OUT_OF_RANGE = 'rounds_out_of_range'.freeze

  attr_reader :rounds, :round, :results, :status

  def self.valid_rounds?(rounds)
    rounds.between?(MIN_ROUNDS, MAX_ROUNDS)
  end

  def initialize(rounds = DEFAULT_ROUNDS)
    unless self.class.valid_rounds?(rounds)
      raise ArgumentError, "rounds_out_of_range: #{rounds} is not in #{MIN_ROUNDS}..#{MAX_ROUNDS}"
    end

    @rounds = rounds
    start_rounds
  end

  def over? = @status != IN_PROGRESS

  def x_wins = @results.count { |result| result == X_WINS }
  def o_wins = @results.count { |result| result == O_WINS }
  def draws = @results.count { |result| result == DRAW }
  def played = x_wins + o_wins + draws

  def completed_rounds
    @results.count { |result| !result.nil? }
  end

  def remaining_rounds = over? ? 0 : @rounds - completed_rounds

  def round_number
    completed = completed_rounds
    over? || @round.over? ? completed : completed + 1
  end

  def win_target = (@rounds / 2) + 1

  # Places the active mark on the current round. Returns nil on success, or a
  # rejection string without changing the match.
  def place(square)
    return MATCH_OVER if over?
    return ROUND_OVER if @round.over?

    rejected = @round.place(square)
    return rejected if rejected

    if @round.over?
      index = completed_rounds
      @results[index] = @round.status
      @status = decide
    end
    nil
  end

  # Starts the next round after the current one has finished.
  def next_round
    return MATCH_OVER if over?
    return ROUND_IN_PROGRESS unless @round.over?

    first = (completed_rounds & 1) == 0 ? TicTacToeRound::X : TicTacToeRound::O
    @round = TicTacToeRound.new(first)
    nil
  end

  # Starts a fresh match with the same number of rounds.
  def reset
    start_rounds
    nil
  end

  # Resets with a new format; a rejection string leaves the match unchanged.
  def reset_with_rounds(rounds)
    return ROUNDS_OUT_OF_RANGE unless self.class.valid_rounds?(rounds)

    @rounds = rounds
    start_rounds
    nil
  end

  def status_name
    case @status
    when IN_PROGRESS then 'in_progress'
    when X_WINS then 'x_wins'
    when O_WINS then 'o_wins'
    else 'draw'
    end
  end

  private

  def start_rounds
    @round = TicTacToeRound.new(TicTacToeRound::X)
    @results = Array.new(@rounds, nil)
    @status = IN_PROGRESS
  end

  def decide
    x = x_wins
    o = o_wins
    remaining = @rounds - completed_rounds
    if x > o + remaining
      X_WINS
    elsif o > x + remaining
      O_WINS
    elsif remaining == 0
      DRAW
    else
      IN_PROGRESS
    end
  end
end

class TicTacToe < App
  NEXT_BUTTON = 0
  NEW_BUTTON = 1
  BUTTON_LABELS = ['Next Round', 'New Match'].freeze

  MARK_X_COLOR = 0xFFFF6B95
  MARK_O_COLOR = 0xFF4C9AFF

  attr_reader :game

  def title = 'Tic-Tac-Toe'
  def icon_glyph = 'X'
  def icon_color = 0xFF0EA5E9
  def initial_size = [480, 560]

  def initialize
    super
    @game = TicTacToeGame.new(TicTacToeGame::DEFAULT_ROUNDS)
    @cursor = 4
    @hot_cell = -1
    @hot_button = -1
    @message = ''
  end

  # ---- actions ----

  def place_at(square)
    rejected = @game.place(square)
    if rejected.nil?
      @cursor = square
      @message = ''
    elsif rejected == TicTacToeRound::OCCUPIED
      @message = 'That square is already taken.'
    elsif rejected == TicTacToeGame::ROUND_OVER
      @message = 'This round is over. Start the Next Round.'
    elsif rejected == TicTacToeGame::MATCH_OVER
      @message = 'This match is over. Start a New Match.'
    else
      @message = ''
    end
    invalidate
  end

  def next_round
    rejected = @game.next_round
    if rejected == TicTacToeGame::ROUND_IN_PROGRESS
      @message = 'Finish this round before starting the next.'
    elsif rejected == TicTacToeGame::MATCH_OVER
      @message = 'This match is over. Start a New Match.'
    else
      @cursor = 4
      @message = ''
    end
    invalidate
  end

  def new_match
    @game.reset
    @cursor = 4
    @message = ''
    invalidate
  end

  def next_enabled? = @game.round.over? && !@game.over?

  # ---- events ----

  def key(event)
    case event.name
    when 'left' then move_cursor(-1, 0)
    when 'right' then move_cursor(1, 0)
    when 'up' then move_cursor(0, -1)
    when 'down' then move_cursor(0, 1)
    when 'enter', 'space' then place_at(@cursor)
    when 'n' then next_round
    when 'r' then new_match
    else number_key(event.char)
    end
  end

  def number_key(char)
    return unless char.size == 1 && '123456789'.include?(char)

    place_at(char.to_i - 1)
  end

  def move_cursor(across, down)
    column = ((@cursor % 3) + across).clamp(0, 2)
    row = ((@cursor / 3) + down).clamp(0, 2)
    @cursor = (row * 3) + column
    @message = ''
    invalidate
  end

  def mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    cell = cell_at(event.x, event.y)
    button = button_at(event.x, event.y)
    case event.kind
    when 'move' then hover(cell, button)
    when 'down' then press(cell, button)
    end
  end

  def clear_hover
    return if @hot_cell < 0 && @hot_button < 0

    @hot_cell = -1
    @hot_button = -1
    invalidate
  end

  def hover(cell, button)
    return if cell == @hot_cell && button == @hot_button

    @hot_cell = cell
    @hot_button = button
    invalidate
  end

  def press(cell, button)
    if button == NEXT_BUTTON
      next_round if next_enabled?
    elsif button == NEW_BUTTON
      new_match
    elsif cell >= 0
      place_at(cell)
    end
  end

  # ---- geometry ----

  def compact? = height < 330
  def margin = width < 280 ? 10 : 16
  def header_h = compact? ? 34 : 78
  def footer_h = compact? ? 38 : 64

  def board_side
    across = width - (2 * margin)
    down = height - header_h - footer_h - 8
    side = [across, down].min
    side < 24 ? 24 : side
  end

  def board_left = (width - board_side) / 2
  def board_top = header_h + [(height - header_h - footer_h - board_side) / 2, 0].max
  def board_pad = [board_side / 30, 4].max
  def cell_gap = [board_side / 80, 2].max
  def cell_size = [(board_side - (2 * board_pad) - (2 * cell_gap)) / 3, 1].max
  def grid_left = board_left + ((board_side - ((3 * cell_size) + (2 * cell_gap))) / 2)
  def grid_top = board_top + ((board_side - ((3 * cell_size) + (2 * cell_gap))) / 2)

  def cell_x(cell) = grid_left + ((cell % 3) * (cell_size + cell_gap))
  def cell_y(cell) = grid_top + ((cell / 3) * (cell_size + cell_gap))

  def cell_at(x, y)
    cell = 0
    while cell < TicTacToeRound::BOARD_LEN
      return cell if UI.inside?([cell_x(cell), cell_y(cell), cell_size, cell_size], x, y)

      cell += 1
    end
    -1
  end

  def button_h = compact? ? 24 : 32

  def button_w
    room = width - (2 * margin)
    w = (room - 8) / 2
    w > 170 ? 170 : w
  end

  def button_x(index)
    gap = 8
    total = (2 * button_w) + gap
    ((width - total) / 2) + (index * (button_w + gap))
  end

  def button_y = height - footer_h + (compact? ? 6 : 8)

  def button_rect(index) = [button_x(index), button_y, button_w, button_h]

  def button_at(x, y)
    index = 0
    while index < BUTTON_LABELS.size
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

  def draw_header(canvas)
    score = "X #{@game.x_wins}  •  O #{@game.o_wins}  •  Draws #{@game.draws}"
    if compact?
      line = "#{score}  •  #{status_text}"
      UI.text_fit(canvas, margin, 9, line, width - (2 * margin), status_color)
    else
      canvas.text_center(0, 14, width, 26, score, Theme::TEXT, Gfx::TITLE)
      canvas.text_center(0, 46, width, 20, status_text, status_color, Gfx::UI)
    end
  end

  def status_text
    return @message unless @message.empty?

    if @game.over?
      case @game.status
      when TicTacToeGame::X_WINS then 'X wins the match!'
      when TicTacToeGame::O_WINS then 'O wins the match!'
      else 'The match is drawn.'
      end
    elsif @game.round.over?
      case @game.round.status
      when TicTacToeRound::X_WINS then "X wins round #{@game.round_number}!"
      when TicTacToeRound::O_WINS then "O wins round #{@game.round_number}!"
      else "Round #{@game.round_number} is drawn."
      end
    else
      "Round #{@game.round_number} of #{@game.rounds}  •  #{mark_name(@game.round.turn)} to move"
    end
  end

  def status_color
    return Theme::YELLOW unless @message.empty?
    return Theme::GREEN if @game.over? && @game.status != TicTacToeGame::DRAW
    return Theme::DIM if @game.over? || @game.round.over?

    Theme::TEXT
  end

  def mark_name(mark) = mark == TicTacToeRound::X ? 'X' : 'O'

  def draw_board(canvas)
    canvas.rrect(board_left, board_top, board_side, board_side, 12, Theme::FIELD)
    canvas.rrect_line(board_left, board_top, board_side, board_side, 12, Theme::BORDER)
    cell = 0
    while cell < TicTacToeRound::BOARD_LEN
      draw_cell(canvas, cell)
      cell += 1
    end
  end

  def draw_cell(canvas, cell)
    x = cell_x(cell)
    y = cell_y(cell)
    radius = (cell_size / 6).clamp(2, 10)
    color = cell_color(cell)
    canvas.rrect(x, y, cell_size, cell_size, radius, color)
    draw_mark(canvas, cell, x, y)
    return unless cell == @cursor && !@game.round.over? && cell_size > 10

    UI.focus_ring(canvas, x + 1, y + 1, cell_size - 2, cell_size - 2, radius)
  end

  def cell_color(cell)
    color = Theme::PANEL
    line = @game.round.winning_line
    color = Gfx.mix(color, Theme.accent, 0.35) if line&.include?(cell)
    color = Gfx.mix(color, 0xFFFFFFFF, 0.08) if cell == @hot_cell && @game.round.legal?(cell)
    color
  end

  def draw_mark(canvas, cell, x, y)
    mark = @game.round.cell(cell)
    return if mark == TicTacToeRound::EMPTY || mark.nil?

    glyph = mark == TicTacToeRound::X ? 'X' : 'O'
    color = mark == TicTacToeRound::X ? MARK_X_COLOR : MARK_O_COLOR
    canvas.text_center(x, y, cell_size, cell_size, glyph, color, mark_font)
  end

  def mark_font
    return Gfx::HUGE if cell_size >= 84
    return Gfx::TITLE if cell_size >= 40
    return Gfx::BOLD if cell_size >= 20

    Gfx::SMALL
  end

  def draw_footer(canvas)
    BUTTON_LABELS.each_with_index do |label, index|
      x, y, w, h = button_rect(index)
      enabled = index == NEXT_BUTTON ? next_enabled? : true
      if enabled
        primary = (index == NEXT_BUTTON) || (index == NEW_BUTTON && @game.over?)
        canvas.button(x, y, w, h, label, hot: @hot_button == index, primary: primary)
      else
        UI.disabled_button(canvas, x, y, w, h, label)
      end
    end
    draw_hint(canvas) unless compact?
  end

  def draw_hint(canvas)
    hint = 'Arrows + Enter place  •  N next round  •  R new match'
    room = width - (2 * margin)
    hint_w = canvas.text_w(hint, Gfx::SMALL)
    if hint_w <= room
      canvas.text((width - hint_w) / 2, height - 21, hint, Theme::DIM, Gfx::SMALL)
    else
      UI.text_fit(canvas, margin, height - 21, hint, room, Theme::DIM, Gfx::SMALL)
    end
  end
end
