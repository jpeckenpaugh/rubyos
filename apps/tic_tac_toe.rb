# Tic-Tac-Toe: a local two-player, best-of-three match.
#
# The rule machine below is ported from ldlt-ttt 0.1.3 (crate lodolite-ttt)
# in jpeckenpaugh/ldlt-games at commit b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-ttt
# Copyright (c) 2026 Jarad Peckenpaugh. MIT License; see that crate's LICENSE.
# The rules own the board, turn, legal moves, transitions and outcomes and do
# not know about drawing or input. The App below only presents those states.

require_relative '../lib/start_screen'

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

# Hand-drawn marks and thick strokes made from the Canvas primitives.
module TicTacToeArt
  # A round-capped stroke: parallel anti-aliased lines offset along (nx, ny)
  # plus filled end caps. Thickness is rounded up to an odd number so the
  # offsets stay symmetric.
  def self.thick_stroke(canvas, x0, y0, x1, y1, thickness, color, offset_x, offset_y)
    t = thickness < 1 ? 1 : thickness
    t += 1 if t.even?
    half = t / 2
    offset = -half
    while offset <= half
      ox = offset_x * offset
      oy = offset_y * offset
      canvas.line(x0 + ox, y0 + oy, x1 + ox, y1 + oy, color)
      offset += 1
    end
    return if half < 1

    canvas.circle(x0, y0, half, color)
    canvas.circle(x1, y1, half, color)
  end

  def self.mark(canvas, mark, cx, cy, half, color, fill)
    thickness = half <= 3 ? 1 : [(half / 4), 2].max
    if mark == TicTacToeRound::X
      thick_stroke(canvas, cx - half, cy - half, cx + half, cy + half, thickness, color, 1, -1)
      thick_stroke(canvas, cx + half, cy - half, cx - half, cy + half, thickness, color, 1, 1)
    else
      canvas.circle(cx, cy, half, color)
      inner = half - thickness
      canvas.circle(cx, cy, inner, fill) if inner >= 1
    end
  end
end

# A small deterministic opponent for one-player Tic-Tac-Toe. It takes a win,
# blocks an immediate loss, prefers the centre, then corners, then any square.
module TicTacToeCpu
  ORDER = [4, 0, 2, 6, 8, 1, 3, 5, 7].freeze

  def self.select_cell(round)
    return -1 unless round.turn == TicTacToeRound::O && !round.over?

    cell = winning_cell(round, TicTacToeRound::O)
    return cell if cell >= 0

    cell = winning_cell(round, TicTacToeRound::X)
    return cell if cell >= 0

    index = 0
    while index < ORDER.size
      square = ORDER[index]
      return square if round.legal?(square)

      index += 1
    end
    -1
  end

  def self.winning_cell(round, mark)
    index = 0
    while index < TicTacToeRound::WIN_LINES.size
      line = TicTacToeRound::WIN_LINES[index]
      found = line_completion(round, line, mark)
      return found if found >= 0

      index += 1
    end
    -1
  end

  def self.line_completion(round, line, mark)
    empty = -1
    marks = 0
    index = 0
    while index < 3
      value = round.cell(line[index])
      return -1 if value != mark && value != TicTacToeRound::EMPTY

      if value == TicTacToeRound::EMPTY
        empty = line[index]
      else
        marks += 1
      end
      index += 1
    end
    marks == 2 && empty >= 0 ? empty : -1
  end
end

class TicTacToe < App
  include StartScreenHost

  MODE_TWO_PLAYERS = 0
  MODE_COMPUTER = 1
  NEXT_BUTTON = 0
  NEW_BUTTON = 1
  BUTTON_LABELS = ['Next Round', 'New Match'].freeze

  MARK_X_COLOR = 0xFFFF6B95
  MARK_O_COLOR = 0xFF4C9AFF
  PLACE_TICKS = 18
  GHOST_ALPHA = 74

  attr_reader :game, :placed_cell, :mode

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
    @placed_cell = -1
    @placed_at = 0
    @mode = MODE_TWO_PLAYERS
    @start = StartScreen.new(self, 'Best-of-three local match')
  end

  def start_open? = @start.open?

  def start_game(players)
    @mode = players == 2 ? MODE_TWO_PLAYERS : MODE_COMPUTER
    new_match
    @start.close
    invalidate
  end

  # ---- actions ----

  def place_at(square)
    return if @start.open? || cpu_turn?

    rejected = @game.place(square)
    if rejected.nil?
      @cursor = square
      @placed_cell = square
      @placed_at = Port.ticks
      @message = ''
      maybe_cpu_move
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
    return if @start.open?

    rejected = @game.next_round
    if rejected == TicTacToeGame::ROUND_IN_PROGRESS
      @message = 'Finish this round before starting the next.'
    elsif rejected == TicTacToeGame::MATCH_OVER
      @message = 'This match is over. Start a New Match.'
    else
      @cursor = 4
      @message = ''
      clear_animation
      maybe_cpu_move
    end
    invalidate
  end

  def new_match
    @game.reset
    @cursor = 4
    @message = ''
    clear_animation
    maybe_cpu_move
    invalidate
  end

  def cpu_turn?
    @mode == MODE_COMPUTER && !@game.over? && !@game.round.over? &&
      @game.round.turn == TicTacToeRound::O
  end

  def maybe_cpu_move
    return unless cpu_turn?

    square = TicTacToeCpu.select_cell(@game.round)
    return if square < 0
    return unless @game.place(square).nil?

    @cursor = square
    @placed_cell = square
    @placed_at = Port.ticks
    @message = ''
  end

  def next_enabled? = @game.round.over? && !@game.over?

  def placement_animating? = @placed_cell >= 0 && (Port.ticks - @placed_at) < PLACE_TICKS

  def clear_animation
    @placed_cell = -1
    @placed_at = 0
  end

  def tick
    return if start_tick?

    screen_fade_update
    return if @placed_cell < 0

    clear_animation unless placement_animating?
    invalidate
  end

  def closed = clear_animation

  # ---- events ----

  def key(event)
    if @start.open?
      @start.key(event)
      return
    end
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
    if @start.open?
      @start.mouse(event)
      return
    end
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
    return if cpu_turn?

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
    if @start.open?
      @start.draw(canvas)
      return
    end
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_board(canvas)
    draw_footer(canvas)
    draw_screen_fade_in(canvas)
  end

  def draw_header(canvas)
    if compact?
      draw_compact_header(canvas)
    else
      draw_normal_header(canvas)
    end
  end

  def draw_compact_header(canvas)
    chip_h = 15
    chip_w = [(width / 4), 58].min
    chip_w = 40 if chip_w < 40
    draw_score_chip(canvas, margin, 3, chip_w, chip_h, TicTacToeRound::X, @game.x_wins)
    draw_score_chip(canvas, width - margin - chip_w, 3, chip_w, chip_h, TicTacToeRound::O, @game.o_wins)
    center_x = margin + chip_w + 4
    center_w = width - (2 * margin) - (2 * chip_w) - 8
    draw_compact_pips(canvas, center_x, 3, center_w, chip_h) if center_w >= 8
    UI.text_fit(canvas, margin, 19, status_text, width - (2 * margin), status_color, Gfx::SMALL)
  end

  def draw_normal_header(canvas)
    chip_h = 24
    chip_w = [(width / 4), 96].min
    chip_w = 56 if chip_w < 56
    draw_score_chip(canvas, margin, 8, chip_w, chip_h, TicTacToeRound::X, @game.x_wins)
    draw_score_chip(canvas, width - margin - chip_w, 8, chip_w, chip_h, TicTacToeRound::O, @game.o_wins)
    center_x = margin + chip_w + 8
    center_w = width - (2 * margin) - (2 * chip_w) - 16
    if center_w >= 24
      draw_pips(canvas, center_x, 8 + ((chip_h - 8) / 2), center_w, 8)
      draw_centered_fit(canvas, center_x, 36, center_w, "Draws #{@game.draws}", Theme::DIM, Gfx::SMALL)
    end
    draw_centered_fit(canvas, margin, 52, width - (2 * margin), status_text, status_color, Gfx::UI)
  end

  def draw_score_chip(canvas, x, y, w, h, mark, wins)
    color = mark_color(mark)
    fill = Gfx.mix(Theme::PANEL, color, 0.28)
    border = Gfx.mix(Theme::BORDER, color, 0.6)
    radius = h >= 20 ? 8 : 5
    canvas.rrect(x, y, w, h, radius, fill)
    canvas.rrect_line(x, y, w, h, radius, border)
    font = h >= 20 ? Gfx::BOLD : Gfx::SMALL
    canvas.text_center(x, y, w, h, "#{mark_name(mark)} #{wins}", Theme::TEXT, font)
  end

  def draw_compact_pips(canvas, x, y, w, h)
    _pip_w, _gap, total = pip_metrics(w)
    pip_h = 7
    draws = "D #{@game.draws}"
    draws_w = canvas.text_w(draws, Gfx::SMALL)
    group_w = total + 6 + draws_w
    if group_w <= w
      left = x + ((w - group_w) / 2)
      draw_pips(canvas, left, y + ((h - pip_h) / 2), total, pip_h)
      canvas.text(left + total + 6, y + 1, draws, Theme::DIM, Gfx::SMALL)
    else
      draw_pips(canvas, x, y + ((h - pip_h) / 2), w, pip_h)
    end
  end

  def pip_metrics(max_w)
    rounds = @game.rounds
    pip_w = compact? ? 8 : 12
    gap = compact? ? 3 : 5
    total = (rounds * pip_w) + ((rounds - 1) * gap)
    if total > max_w
      gap = 1
      pip_w = [(max_w - (rounds - 1)) / rounds, 3].max
      total = (rounds * pip_w) + ((rounds - 1) * gap)
    end
    [pip_w, gap, total]
  end

  def draw_pips(canvas, x, y, max_w, pip_h)
    pip_w, gap, total = pip_metrics(max_w)
    start_x = x + ([max_w - total, 0].max / 2)
    index = 0
    while index < @game.rounds
      result = @game.results[index]
      canvas.rrect(start_x + (index * (pip_w + gap)), y, pip_w, pip_h, pip_h / 2, pip_color(index, result))
      index += 1
    end
  end

  def pip_color(index, result)
    if result == TicTacToeGame::X_WINS
      MARK_X_COLOR
    elsif result == TicTacToeGame::O_WINS
      MARK_O_COLOR
    elsif result == TicTacToeGame::DRAW
      Theme::DIM
    elsif !@game.over? && !@game.round.over? && index == @game.completed_rounds
      Theme::YELLOW
    else
      Theme::BORDER
    end
  end

  def draw_centered_fit(canvas, x, y, w, text, color, font)
    text_w = canvas.text_w(text, font)
    if text_w <= w
      canvas.text(x + ((w - text_w) / 2), y, text, color, font)
    else
      UI.text_fit(canvas, x, y, text, w, color, font)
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
      "Round #{@game.round_number} of #{@game.rounds}  •  #{turn_label} to move"
    end
  end

  def turn_label
    return mark_name(@game.round.turn) unless @mode == MODE_COMPUTER

    @game.round.turn == TicTacToeRound::O ? 'O (CPU)' : 'X (You)'
  end

  def status_color
    return Theme::YELLOW unless @message.empty?
    return Theme::GREEN if @game.over? && @game.status != TicTacToeGame::DRAW
    return Theme::DIM if @game.over? || @game.round.over?

    Theme::TEXT
  end

  def mark_name(mark) = mark == TicTacToeRound::X ? 'X' : 'O'
  def mark_color(mark) = mark == TicTacToeRound::X ? MARK_X_COLOR : MARK_O_COLOR
  def win_color = @game.round.status == TicTacToeRound::O_WINS ? MARK_O_COLOR : MARK_X_COLOR

  def draw_board(canvas)
    canvas.rrect(board_left, board_top, board_side, board_side, 12, Theme::FIELD)
    canvas.rrect_line(board_left, board_top, board_side, board_side, 12, Theme::BORDER)
    cell = 0
    while cell < TicTacToeRound::BOARD_LEN
      draw_cell(canvas, cell)
      cell += 1
    end
    draw_winning_line(canvas)
  end

  def draw_cell(canvas, cell)
    x = cell_x(cell)
    y = cell_y(cell)
    radius = (cell_size / 6).clamp(2, 10)
    color = cell_color(cell)
    canvas.rrect(x, y, cell_size, cell_size, radius, color)
    canvas.rrect_line(x, y, cell_size, cell_size, radius, Gfx.alpha(win_color, 220)) if winning_cell?(cell)
    draw_mark(canvas, cell, x, y, color)
    draw_ghost(canvas, cell, x, y, color)
    return unless cell == @cursor && !@game.round.over? && cell_size > 10

    UI.focus_ring(canvas, x + 1, y + 1, cell_size - 2, cell_size - 2, radius)
  end

  def winning_cell?(cell)
    line = @game.round.winning_line
    !line.nil? && line.include?(cell)
  end

  def cell_color(cell)
    color = Theme::PANEL
    if winning_cell?(cell)
      color = Gfx.mix(color, win_color, 0.38)
    elsif cell == @hot_cell && @game.round.legal?(cell)
      color = Gfx.mix(color, 0xFFFFFFFF, 0.08)
    end
    color
  end

  def draw_mark(canvas, cell, x, y, fill)
    mark = @game.round.cell(cell)
    return if mark == TicTacToeRound::EMPTY || mark.nil?

    scale = 1.0
    alpha = 255
    if cell == @placed_cell
      elapsed = Port.ticks - @placed_at
      if elapsed >= 0 && elapsed < PLACE_TICKS
        progress = elapsed.to_f / PLACE_TICKS
        ease = 1.0 - ((1.0 - progress) * (1.0 - progress))
        scale = 0.55 + (0.45 * ease)
        alpha = (96 + (159 * ease)).to_i
      end
    end
    cx = x + (cell_size / 2)
    cy = y + (cell_size / 2)
    inset = [cell_size / 4, 2].max
    base_half = [(cell_size / 2) - inset, 1].max
    half = [(base_half * scale).round, 1].max
    TicTacToeArt.mark(canvas, mark, cx, cy, half, Gfx.alpha(mark_color(mark), alpha), fill)
  end

  def draw_ghost(canvas, cell, x, y, fill)
    return unless cell == @hot_cell && @game.round.legal?(cell)

    cx = x + (cell_size / 2)
    cy = y + (cell_size / 2)
    inset = [cell_size / 4, 2].max
    half = [(cell_size / 2) - inset, 1].max
    color = Gfx.alpha(mark_color(@game.round.turn), GHOST_ALPHA)
    TicTacToeArt.mark(canvas, @game.round.turn, cx, cy, half, color, fill)
  end

  def draw_winning_line(canvas)
    line = @game.round.winning_line
    return if line.nil? || line.size < 3

    first = line[0]
    last = line[2]
    x0 = cell_x(first) + (cell_size / 2)
    y0 = cell_y(first) + (cell_size / 2)
    x1 = cell_x(last) + (cell_size / 2)
    y1 = cell_y(last) + (cell_size / 2)
    nx = 0
    ny = 0
    if x0 == x1
      nx = 1
    elsif y0 == y1
      ny = 1
    elsif ((x1 > x0) && (y1 > y0)) || ((x1 < x0) && (y1 < y0))
      nx = 1
      ny = -1
    else
      nx = 1
      ny = 1
    end
    thickness = (cell_size / 10).clamp(2, 9)
    TicTacToeArt.thick_stroke(canvas, x0, y0, x1, y1, thickness + 2, 0x99000000, nx, ny)
    TicTacToeArt.thick_stroke(canvas, x0, y0, x1, y1, thickness, win_color, nx, ny)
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
