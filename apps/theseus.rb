# Theseus: Claude Shannon's maze-solving mouse, with an editable 5x5 maze.
#
# The rule machine below is ported from ldlt-theseus 0.1.3 in
# jpeckenpaugh/ldlt-games at commit b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-theseus
# Copyright (c) 2026 Jarad Peckenpaugh. The crate is dual-licensed
# MIT OR Apache-2.0; this Ruby port uses the MIT option. Permission is hereby
# granted, free of charge, to any person obtaining a copy of this software and
# associated documentation files (the "Software"), to deal in the Software
# without restriction, including without limitation the rights to use, copy,
# modify, merge, publish, distribute, sublicense, and/or sell copies of the
# Software, and to permit persons to whom the Software is furnished to do so,
# subject to the following conditions: The above copyright notice and this
# permission notice shall be included in all copies or substantial portions of
# the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO
# EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES
# OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
# ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.
#
# The rules own the maze, relay memory, position, heading, mode, counters and
# status, and do not know about drawing, input or the OS clock.

# Constants and small direction helpers shared by the rule classes.
module TheseusRules
  GRID = 5
  N_CELLS = 25
  N_ACTIONS = 4
  GOAL_TIMEOUT = 24
  N_OBS = 168

  # Directions in observation order: North, East, South, West.
  NORTH = 0
  EAST = 1
  SOUTH = 2
  WEST = 3
  DIRECTIONS = [NORTH, EAST, SOUTH, WEST].freeze
  ROW_DELTA = [-1, 0, 1, 0].freeze
  COL_DELTA = [0, 1, 0, -1].freeze

  CLOCKWISE = 0
  COUNTER_CLOCKWISE = 1

  EXPLORE = 0
  GOAL = 1
  RUNNING = 0
  SOLVED = 1

  def self.opposite(direction) = (direction + 2) & 3

  def self.turn(direction, turn_direction)
    turn_direction == CLOCKWISE ? ((direction + 1) & 3) : ((direction + 3) & 3)
  end

  def self.direction_name(direction) = %w[N E S W][direction]
  def self.mode_name(mode) = mode == GOAL ? 'Goal' : 'Explore'
  def self.status_name(status) = status == SOLVED ? 'Solved' : 'Running'
end

# A cell in the 5x5 maze, stored as a row-major index 0..24.
class TheseusCell
  include TheseusRules

  attr_reader :index

  def initialize(row, col)
    unless row.between?(0, GRID - 1) && col.between?(0, GRID - 1)
      raise ArgumentError, "cell out of range: (#{row},#{col})"
    end

    @index = (row * GRID) + col
  end

  def self.from_index(index)
    return nil if index < 0 || index >= N_CELLS

    new(index / GRID, index % GRID)
  end

  def row = @index / GRID
  def col = @index % GRID

  def neighbor(direction)
    next_row = row + ROW_DELTA[direction]
    next_col = col + COL_DELTA[direction]
    return nil if next_row < 0 || next_row >= GRID || next_col < 0 || next_col >= GRID

    TheseusCell.new(next_row, next_col)
  end

  def ==(other)
    other.is_a?(TheseusCell) && @index == other.index
  end

  def to_s = "(#{row},#{col})"
end

# Raised by TheseusMaze.from_ascii for malformed 11-line layouts.
class TheseusMazeParseError < StandardError
  attr_reader :kind, :line, :cell, :found

  def initialize(kind, message, line = -1, cell = -1, found = -1)
    super(message)
    @kind = kind
    @line = line
    @cell = cell
    @found = found
  end
end

# The reconfigurable 5x5 maze. Walls live on cell edges:
# horizontal has 6 rows x 5 columns = 30 bits; vertical has 5 rows x 6
# columns = 30 bits. The two cells sharing an interior wall see one bit.
class TheseusMaze
  include TheseusRules

  H_MASK = (1 << 30) - 1
  V_MASK = (1 << 30) - 1
  # Top and bottom boundary rows, and left and right boundary columns.
  BOUNDARY_H = 0x3E00001F
  BOUNDARY_V = 0x21861861

  def self.open = new
  def self.boundary = new
  def self.from_masks(horizontal, vertical) = new(horizontal, vertical)

  # Parse the 11-line ASCII layout used by raigl/TheseusSimProcessing mazes.
  def self.from_ascii(text)
    lines = ascii_lines(text)
    maze = new
    parse_horizontal_walls(maze, lines)
    parse_vertical_walls(maze, lines)
    maze
  end

  def self.ascii_lines(text)
    lines = []
    text.split("\n", -1).each do |raw|
      line = trim_ascii_line(raw)
      next if line.empty?

      if lines.size >= 11
        raise TheseusMazeParseError.new(:wrong_line_count,
                                        "expected 11 lines, found #{lines.size + 1}",
                                        -1, -1, lines.size + 1)
      end
      lines << line
    end
    if lines.size != 11
      raise TheseusMazeParseError.new(:wrong_line_count, "expected 11 lines, found #{lines.size}",
                                      -1, -1, lines.size)
    end
    lines
  end

  def self.trim_ascii_line(raw)
    line = raw.dup
    line.chop! if line.end_with?("\n")
    line.chop! if line.end_with?("\r")
    line.chop! while line.end_with?(' ', "\r")
    line
  end

  def self.parse_horizontal_walls(maze, lines)
    row = 1
    while row < GRID
      line = lines[2 * row]
      col = 0
      while col < GRID
        start = (3 * col) + 1
        a = start < line.length ? line[start] : ' '
        b = start + 1 < line.length ? line[start + 1] : ' '
        if a == '-' && b == '-'
          maze.set_h(row, col, true)
        elsif a == ' ' && b == ' '
          maze.set_h(row, col, false)
        else
          raise TheseusMazeParseError.new(:bad_horizontal_segment,
                                          "bad horizontal segment at line #{2 * row}, cell #{col}",
                                          2 * row, col)
        end
        col += 1
      end
      row += 1
    end
  end

  def self.parse_vertical_walls(maze, lines)
    row = 0
    while row < GRID
      line = lines[(2 * row) + 1]
      col = 1
      while col < GRID
        ch = 3 * col < line.length ? line[3 * col] : ' '
        if ch == '|'
          maze.set_v(row, col, true)
        elsif ch == ' '
          maze.set_v(row, col, false)
        else
          raise TheseusMazeParseError.new(:bad_vertical_segment,
                                          "bad vertical segment at line #{(2 * row) + 1}, cell #{col}",
                                          (2 * row) + 1, col)
        end
        col += 1
      end
      row += 1
    end
  end

  def initialize(horizontal = 0, vertical = 0)
    @horizontal = (horizontal & H_MASK) | BOUNDARY_H
    @vertical = (vertical & V_MASK) | BOUNDARY_V
  end

  def horizontal_mask = @horizontal
  def vertical_mask = @vertical

  def wall?(cell, direction)
    row = cell.row
    col = cell.col
    case direction
    when NORTH then bit?(@horizontal, (row * GRID) + col)
    when SOUTH then bit?(@horizontal, ((row + 1) * GRID) + col)
    when WEST then bit?(@vertical, (row * (GRID + 1)) + col)
    else bit?(@vertical, (row * (GRID + 1)) + col + 1)
    end
  end

  # Boundary walls cannot be removed.
  def set_wall(cell, direction, present)
    row = cell.row
    col = cell.col
    case direction
    when NORTH then set_h(row, col, present) if row > 0
    when SOUTH then set_h(row + 1, col, present) if row + 1 < GRID
    when WEST then set_v(row, col, present) if col > 0
    else set_v(row, col + 1, present) if col + 1 < GRID
    end
  end

  def toggle_wall(cell, direction)
    set_wall(cell, direction, !wall?(cell, direction))
  end

  def set_h(row, col, present)
    @horizontal = set_bit(@horizontal, (row * GRID) + col, present)
  end

  def set_v(row, col, present)
    @vertical = set_bit(@vertical, (row * (GRID + 1)) + col, present)
  end

  def bit?(mask, index) = ((mask >> index) & 1) == 1

  def set_bit(mask, index, present)
    return mask | (1 << index) if present

    mask & ~(1 << index)
  end
end

# Outcome of one apply or autopilot_step.
class TheseusStepResult
  attr_reader :valid, :moved, :bumped, :reached_goal, :timed_out,
              :from, :to, :direction, :mode, :status

  def initialize(valid, moved, bumped, reached_goal, timed_out,
                 from, to, direction, mode, status)
    @valid = valid
    @moved = moved
    @bumped = bumped
    @reached_goal = reached_goal
    @timed_out = timed_out
    @from = from
    @to = to
    @direction = direction
    @mode = mode
    @status = status
  end

  def valid? = @valid
  def moved? = @moved
  def bumped? = @bumped
  def reached_goal? = @reached_goal
  def timed_out? = @timed_out
  def advanced? = @moved || @bumped
  def advanced = @moved || @bumped
end

# Counters for one policy or autopilot run.
class TheseusRunSummary
  attr_reader :steps, :moves, :bumps, :timeouts

  def initialize
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
  end

  def record(result)
    @steps += 1
    @moves += 1 if result.moved
    @bumps += 1 if result.bumped
    @timeouts += 1 if result.timed_out
  end

  def ==(other)
    other.is_a?(TheseusRunSummary) && @steps == other.steps && @moves == other.moves &&
      @bumps == other.bumps && @timeouts == other.timeouts
  end
end

# The Theseus relay machine. Explicit fields mirror ldlt_theseus::Theseus.
class TheseusMachine
  include TheseusRules

  attr_reader :maze, :memory, :pos, :heading, :goal, :mode, :entry,
              :entry_lock, :just_entered, :goal_moves, :run_moves, :status, :turn

  def self.with_turn(maze, start, goal, turn) = new(maze, start, goal, turn)

  def self.from_ascii(text, start, goal)
    new(TheseusMaze.from_ascii(text), start, goal)
  end

  def initialize(maze, start, goal, turn = CLOCKWISE)
    @maze = maze
    @memory = Array.new(N_CELLS, EAST)
    @pos = start
    @heading = EAST
    @goal = goal
    @mode = EXPLORE
    @entry = nil
    @entry_lock = false
    @just_entered = false
    @goal_moves = 0
    @run_moves = 0
    @status = RUNNING
    @turn = turn
  end

  # Reset position and counters for a new exploration run; memory is kept.
  def start_explore(start) = start_run(start, EXPLORE)

  # Reset position and counters for a new goal run; memory is kept.
  def start_goal_run(start) = start_run(start, GOAL)

  def start_run(start, mode)
    @pos = start
    @heading = EAST
    @mode = mode
    @entry = nil
    @entry_lock = false
    @just_entered = false
    @goal_moves = 0
    @run_moves = 0
    @status = RUNNING
  end

  # Manual placement: heading follows this cell's memory, mode is kept.
  def place_mouse(cell)
    @pos = cell
    @heading = @memory[cell.index]
    @entry = nil
    @entry_lock = false
    @just_entered = false
    @goal_moves = 0
    @run_moves = 0
    @status = RUNNING
  end

  def reset_memory(direction)
    index = 0
    while index < N_CELLS
      @memory[index] = direction
      index += 1
    end
  end

  def set_wall(cell, direction, present) = @maze.set_wall(cell, direction, present)
  def toggle_wall(cell, direction) = @maze.toggle_wall(cell, direction)
  def position = @pos
  def turn_direction = @turn

  def goal=(goal)
    @goal = goal
    @status = RUNNING if @status == SOLVED
  end

  def open?(direction) = !@maze.wall?(@pos, direction)

  def turn_direction=(turn)
    @turn = turn
  end

  def memory_at(cell) = @memory[cell.index]
  def set_memory(cell, direction) = @memory[cell.index] = direction

  # Action-driven surface: turn to face direction and attempt that step.
  def apply(direction)
    from = @pos
    return step_result(false, false, false, false, false, from, from, direction) if @status == SOLVED

    @heading = direction
    @memory[from.index] = direction
    if @maze.wall?(from, direction)
      @memory[from.index] = TheseusRules.turn(@memory[from.index], @turn)
      @just_entered = false
      return step_result(true, false, true, false, false, from, from, direction)
    end

    to = from.neighbor(direction)
    raise 'passable wall has no on-board neighbor' if to.nil?

    @pos = to
    @heading = direction
    @entry = TheseusRules.opposite(direction)
    @entry_lock = true
    @just_entered = true
    @run_moves += 1
    @goal_moves += 1 if @mode == GOAL
    reached_goal = to == @goal
    @status = SOLVED if reached_goal
    step_result(true, true, false, reached_goal, false, from, to, direction)
  end

  # Advance Shannon's explore/goal strategy by one decision.
  def autopilot_step
    return nil if @status == SOLVED

    if @mode == GOAL && @goal_moves > GOAL_TIMEOUT
      @mode = EXPLORE
      @goal_moves = 0
      @just_entered = false
      return step_result(true, false, false, false, true, @pos, @pos, @heading)
    end

    stored = @memory[@pos.index]
    outdir = if @mode == EXPLORE && @just_entered
               TheseusRules.turn(stored, @turn)
             else
               stored
             end
    if @entry_lock && @entry && outdir == @entry
      outdir = TheseusRules.turn(outdir, @turn)
      @entry_lock = false
    end
    @just_entered = false
    apply(outdir)
  end

  # Run the strategy up to max_steps calls; nil means the limit was hit.
  def run_autopilot(max_steps) = run_autopilot_summary(max_steps)&.steps

  def run_autopilot_summary(max_steps)
    summary = TheseusRunSummary.new
    return summary if @status == SOLVED

    step = 0
    while step < max_steps
      result = autopilot_step
      return summary if result.nil?

      summary.record(result)
      step += 1
    end
    nil
  end

  # A policy object answers next_action(machine) with a direction 0..3.
  def run_policy(max_steps, policy)
    summary = TheseusRunSummary.new
    return summary if @status == SOLVED

    step = 0
    while step < max_steps
      result = apply(policy.next_action(self))
      summary.record(result)
      return summary if @status == SOLVED

      step += 1
    end
    nil
  end

  def action_mask
    value = @status == RUNNING ? 1.0 : 0.0
    [value, value, value, value]
  end

  def open_mask
    DIRECTIONS.map do |direction|
      @status == RUNNING && !@maze.wall?(@pos, direction) ? 1.0 : 0.0
    end
  end

  private

  def step_result(valid, moved, bumped, reached_goal, timed_out, from, to, direction)
    TheseusStepResult.new(valid, moved, bumped, reached_goal, timed_out,
                          from, to, direction, @mode, @status)
  end
end

# UI constants shared by the app and its layout/drawing helpers.
module TheseusUi
  WALL_MODE = 0
  START_MODE = 1
  GOAL_MODE = 2
  EDIT_LABELS = %w[Wall Start Goal].freeze
  ACTION_LABELS = %w[Step Run Trace Reset].freeze
  ARROWS = %w[↑ → ↓ ←].freeze
  ARROW_DIRS = { 'up' => TheseusRules::NORTH, 'right' => TheseusRules::EAST,
                 'down' => TheseusRules::SOUTH, 'left' => TheseusRules::WEST }.freeze
  STEP_TICKS = 12
  DEFAULT_MAZE = [
    '+--+--+--+--+--+',
    '|              |',
    '+  +--+--+  +  +',
    '|              |',
    '+--+  +--+--+  +',
    '|     |        |',
    '+  +  +--+  +  +',
    '|  |     |     |',
    '+  +--+  +--+  +',
    '|              |',
    '+--+--+--+--+--+'
  ].join("\n").freeze
end

# Geometry and hit testing for the 5x5 board and the button rows.
module TheseusGeometry
  include TheseusRules
  include TheseusUi

  def compact? = width < 340 || height < 330
  def margin = compact? ? 6 : 16
  def gap = compact? ? 4 : 8
  def mode_button_h = compact? ? 18 : 26
  def action_button_h = compact? ? 20 : 32
  def mode_button_w = [((width - (2 * margin)) - (2 * gap)) / 3, 20].max.clamp(20, 110)
  def action_button_w = [((width - (2 * margin)) - (3 * gap)) / 4, 20].max.clamp(20, 100)
  def mode_y = compact? ? 20 : 54
  def action_y = compact? ? height - 4 - action_button_h : height - 76

  def mode_button_rect(index)
    total = (EDIT_LABELS.size * mode_button_w) + ((EDIT_LABELS.size - 1) * gap)
    x = ((width - total) / 2) + (index * (mode_button_w + gap))
    [x, mode_y, mode_button_w, mode_button_h]
  end

  def action_button_rect(index)
    total = (ACTION_LABELS.size * action_button_w) + ((ACTION_LABELS.size - 1) * gap)
    x = ((width - total) / 2) + (index * (action_button_w + gap))
    [x, action_y, action_button_w, action_button_h]
  end

  def mode_button_at(x, y)
    index = 0
    while index < EDIT_LABELS.size
      return index if UI.inside?(mode_button_rect(index), x, y)

      index += 1
    end
    -1
  end

  def action_button_at(x, y)
    index = 0
    while index < ACTION_LABELS.size
      return index if UI.inside?(action_button_rect(index), x, y)

      index += 1
    end
    -1
  end

  def board_top = compact? ? mode_y + mode_button_h + 3 : mode_y + mode_button_h + 8
  def board_bottom = compact? ? action_y - 3 : action_y - 8

  def board_side
    across = width - (2 * margin)
    down = board_bottom - board_top
    side = [across, down].min
    side < 25 ? 25 : side
  end

  def board_left = (width - board_side) / 2
  def board_y = board_top + [(board_bottom - board_top - board_side) / 2, 0].max
  def wall_thickness = [board_side / 95, 2].max.clamp(2, 4)
  def board_pad = [wall_thickness + 2, 4].max

  def cell_size
    size = (board_side - (2 * board_pad)) / GRID
    size < 4 ? 4 : size
  end

  def grid_left = board_left + ((board_side - (GRID * cell_size)) / 2)
  def grid_top = board_y + ((board_side - (GRID * cell_size)) / 2)
  def cell_x(index) = grid_left + ((index % GRID) * cell_size)
  def cell_y(index) = grid_top + ((index / GRID) * cell_size)
  def cell_cx(index) = cell_x(index) + (cell_size / 2)
  def cell_cy(index) = cell_y(index) + (cell_size / 2)

  def cell_center(index)
    [cell_cx(index), cell_cy(index)]
  end

  def cell_at(x, y)
    return -1 if x < grid_left || y < grid_top

    col = (x - grid_left) / cell_size
    row = (y - grid_top) / cell_size
    col < GRID && row < GRID ? (row * GRID) + col : -1
  end

  def wall_at(x, y)
    half = cell_size / 2
    return nil if x < grid_left - half || x > grid_left + (GRID * cell_size) + half
    return nil if y < grid_top - half || y > grid_top + (GRID * cell_size) + half

    threshold = [cell_size * 2 / 7, 4].max
    vertical = vertical_wall_near(x, y, threshold)
    horizontal = horizontal_wall_near(x, y, threshold)
    return nil if vertical.nil? && horizontal.nil?
    return [vertical[0], vertical[1]] if horizontal.nil? || (!vertical.nil? && vertical[2] <= horizontal[2])

    [horizontal[0], horizontal[1]]
  end

  def vertical_wall_near(x, y, threshold)
    best = nil
    best_distance = threshold + 1
    col = 1
    while col < GRID
      line_x = grid_left + (col * cell_size)
      distance = (x - line_x).abs
      if distance <= threshold && y >= grid_top && y < grid_top + (GRID * cell_size) &&
         distance < best_distance
        row = ((y - grid_top) / cell_size).clamp(0, GRID - 1)
        best = [((row * GRID) + col - 1), EAST, distance]
        best_distance = distance
      end
      col += 1
    end
    best
  end

  def horizontal_wall_near(x, y, threshold)
    best = nil
    best_distance = threshold + 1
    row = 1
    while row < GRID
      line_y = grid_top + (row * cell_size)
      distance = (y - line_y).abs
      if distance <= threshold && x >= grid_left && x < grid_left + (GRID * cell_size) &&
         distance < best_distance
        col = ((x - grid_left) / cell_size).clamp(0, GRID - 1)
        best = [(((row - 1) * GRID) + col), SOUTH, distance]
        best_distance = distance
      end
      row += 1
    end
    best
  end
end

# Drawing the header, maze, trail, memory arrows, mouse, walls and controls.
module TheseusPainting
  include TheseusRules
  include TheseusUi

  def draw(canvas)
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_board(canvas)
    draw_footer(canvas)
  end

  def draw_header(canvas)
    if compact?
      UI.text_fit(canvas, margin, 4, status_text, width - (2 * margin), status_color, Gfx::SMALL)
    else
      UI.text_fit(canvas, margin, 12, status_text, width - (2 * margin), status_color, Gfx::BOLD)
      draw_stats(canvas)
    end
    EDIT_LABELS.each_with_index do |label, index|
      x, y, w, h = mode_button_rect(index)
      canvas.button(x, y, w, h, label, hot: @hot_mode == index, primary: @edit_mode == index)
      UI.focus_ring(canvas, x, y, w, h, 7) if @edit_mode == index
    end
  end

  def draw_stats(canvas)
    stats = "Steps #{@steps}  •  Moves #{@moves}  •  Bumps #{@bumps}  •  " \
            "Mode #{TheseusRules.mode_name(@machine.mode)}  •  " \
            "Facing #{TheseusRules.direction_name(@machine.heading)}"
    UI.text_fit(canvas, margin, 33, stats, width - (2 * margin), Theme::DIM, Gfx::SMALL)
  end

  def status_text
    return @message unless @message.empty?
    return "Solved in #{@steps} steps! Press Trace to retrace." if @solved

    if @retracing
      'Retracing the learned route...'
    elsif @running
      "Running Shannon's autopilot..."
    else
      'Edit the maze, then press Step or Run.'
    end
  end

  def status_color
    return Theme::GREEN if @solved
    return Theme::YELLOW if @message.include?('timed out')
    return Theme::DIM if @message.empty? && !@running && !@retracing

    Theme::TEXT
  end

  def draw_board(canvas)
    canvas.rrect(board_left, board_y, board_side, board_side, 10, Theme::FIELD)
    canvas.rrect_line(board_left, board_y, board_side, board_side, 10, Theme::BORDER)
    draw_cells(canvas)
    draw_trail(canvas)
    draw_memory_arrows(canvas)
    draw_walls(canvas)
    draw_mouse(canvas)
    draw_cursor(canvas)
  end

  def draw_cells(canvas)
    index = 0
    while index < N_CELLS
      x = cell_x(index)
      y = cell_y(index)
      color = Theme::PANEL
      color = Gfx.mix(color, Theme::BLUE, 0.22) if index == @start_cell.index
      color = Gfx.mix(color, Theme::GREEN, 0.22) if index == @goal_cell.index
      color = Gfx.mix(color, 0xFFFFFFFF, 0.10) if index == @hot_cell
      canvas.fill(x + 1, y + 1, [cell_size - 2, 1].max, [cell_size - 2, 1].max, color)
      draw_cell_letters(canvas, index, x, y) if cell_size >= 16
      index += 1
    end
  end

  def draw_cell_letters(canvas, index, x, y)
    marker = if index == @start_cell.index
               'S'
             elsif index == @goal_cell.index
               'G'
             end
    return if marker.nil?

    color = index == @start_cell.index ? Theme::BLUE : Theme::GREEN
    font = cell_size >= 30 ? Gfx::BOLD : Gfx::SMALL
    canvas.text(x + 3, y + 2, marker, color, font)
  end

  def draw_trail(canvas)
    color = @retracing ? Theme::YELLOW : Theme::BLUE
    @trail.each do |segment|
      x0 = cell_cx(segment[0])
      y0 = cell_cy(segment[0])
      x1 = cell_cx(segment[1])
      y1 = cell_cy(segment[1])
      canvas.line(x0, y0, x1, y1, color)
      canvas.line(x0 + 1, y0 + 1, x1 + 1, y1 + 1, Gfx.alpha(color, 150))
    end
  end

  def draw_memory_arrows(canvas)
    return if cell_size < 18

    font = cell_size >= 34 ? Gfx::UI : Gfx::SMALL
    color = Gfx.alpha(Theme::DIM, cell_size >= 34 ? 150 : 110)
    index = 0
    while index < N_CELLS
      direction = @machine.memory[index]
      x = cell_x(index)
      y = cell_y(index)
      canvas.text_center(x, y, cell_size, cell_size, ARROWS[direction], color, font)
      index += 1
    end
  end

  def draw_walls(canvas)
    thickness = wall_thickness
    h_mask = @machine.maze.horizontal_mask
    v_mask = @machine.maze.vertical_mask
    row = 0
    while row <= GRID
      col = 0
      while col < GRID
        draw_h_wall(canvas, row, col, thickness, Theme::TEXT) if ((h_mask >> ((row * GRID) + col)) & 1) == 1
        col += 1
      end
      row += 1
    end
    row = 0
    while row < GRID
      col = 0
      while col <= GRID
        draw_v_wall(canvas, row, col, thickness, Theme::TEXT) if ((v_mask >> ((row * (GRID + 1)) + col)) & 1) == 1
        col += 1
      end
      row += 1
    end
    draw_hot_wall(canvas, thickness) if @edit_mode == WALL_MODE && @hot_wall
  end

  def draw_h_wall(canvas, row, col, thickness, color)
    x = grid_left + (col * cell_size)
    y = grid_top + (row * cell_size)
    canvas.fill(x - (thickness / 2), y - (thickness / 2), cell_size + thickness, thickness, color)
  end

  def draw_v_wall(canvas, row, col, thickness, color)
    x = grid_left + (col * cell_size)
    y = grid_top + (row * cell_size)
    canvas.fill(x - (thickness / 2), y - (thickness / 2), thickness, cell_size + thickness, color)
  end

  def draw_hot_wall(canvas, thickness)
    cell = @hot_wall[0]
    direction = @hot_wall[1]
    row = cell / GRID
    col = cell % GRID
    if direction == EAST
      draw_v_wall(canvas, row, col + 1, thickness + 2, Theme::YELLOW)
    else
      draw_h_wall(canvas, row + 1, col, thickness + 2, Theme::YELLOW)
    end
  end

  def draw_mouse(canvas)
    index = @machine.position.index
    cx = cell_cx(index)
    cy = cell_cy(index)
    direction = @machine.heading
    dx = COL_DELTA[direction]
    dy = ROW_DELTA[direction]
    reach = [cell_size / 3, 3].max
    tip_x = cx + (dx * reach)
    tip_y = cy + (dy * reach)
    half = [cell_size / 6, 2].max
    canvas.tri(tip_x, tip_y, cx - (dy * half), cy + (dx * half),
               cx + (dy * half), cy - (dx * half), Theme::TEXT)
    canvas.circle(cx, cy, [cell_size / 6, 2].max, Theme.accent)
  end

  def draw_cursor(canvas)
    x = cell_x(@cursor)
    y = cell_y(@cursor)
    if cell_size >= 10
      UI.focus_ring(canvas, x + 2, y + 2, cell_size - 4, cell_size - 4, 4)
    else
      canvas.rrect_line(x, y, cell_size, cell_size, 1, UI::FOCUS)
    end
  end

  def draw_footer(canvas)
    ACTION_LABELS.each_with_index do |label, index|
      x, y, w, h = action_button_rect(index)
      text = index == 1 && @running ? 'Pause' : label
      primary = index == 0 || (index == 1 && @running)
      canvas.button(x, y, w, h, text, hot: @hot_action == index, primary: primary)
    end
    return if compact?

    hint1 = mode_hint
    hint2 = 'S step • P run • T trace • R reset • 1-3 edit • Shift+arrows wall'
    UI.text_fit(canvas, margin, action_y + action_button_h + 5, hint1, width - (2 * margin),
                Theme::DIM, Gfx::SMALL)
    UI.text_fit(canvas, margin, action_y + action_button_h + 19, hint2, width - (2 * margin),
                Theme::FAINT, Gfx::SMALL)
  end

  def mode_hint
    case @edit_mode
    when WALL_MODE then 'Wall mode: click or drag a wall line, or Shift+arrows from the cursor.'
    when START_MODE then 'Start mode: click a cell or use arrows + Enter to place the mouse.'
    else 'Goal mode: click a cell or use arrows + Enter to place the goal.'
    end
  end
end

class Theseus < App
  include TheseusRules
  include TheseusUi
  include TheseusGeometry
  include TheseusPainting

  attr_reader :machine, :start_cell, :goal_cell, :edit_mode, :cursor, :running, :retracing, :solved,
              :hot_mode, :hot_action, :hot_cell, :hot_wall

  def title = 'Theseus'
  def icon_glyph = '◆'
  def icon_color = 0xFF0EA5E9
  def initial_size = [520, 560]

  def initialize
    super
    @machine = TheseusMachine.new(TheseusMaze.from_ascii(DEFAULT_MAZE),
                                  TheseusCell.new(0, 0), TheseusCell.new(4, 4))
    @start_cell = TheseusCell.new(0, 0)
    @goal_cell = TheseusCell.new(4, 4)
    @edit_mode = WALL_MODE
    @cursor = 0
    @running = false
    @retracing = false
    @solved = false
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
    @trail = []
    @message = ''
    @hot_mode = -1
    @hot_action = -1
    @hot_cell = -1
    @hot_wall = nil
    @drag_wall = nil
    @last_tick = 0
  end

  # ---- actions ----

  def step_once
    stop_animation
    advance_autopilot
  end

  def toggle_run
    if @running
      @running = false
    else
      @message = ''
      @running = true
      @retracing = false if @machine.status == SOLVED
      @last_tick = Port.ticks
    end
    invalidate
  end

  def start_retrace
    stop_animation
    @machine.start_goal_run(@start_cell)
    @retracing = true
    @running = true
    @solved = false
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
    @trail = []
    @message = 'Retracing the learned route...'
    @last_tick = Port.ticks
    invalidate
  end

  def reset_all
    stop_animation
    @machine.reset_memory(EAST)
    @machine.start_explore(@start_cell)
    @solved = false
    @retracing = false
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
    @trail = []
    @message = 'Reset: memory cleared. Press Step or Run.'
    invalidate
  end

  def advance_autopilot
    result = @machine.autopilot_step
    if result.nil?
      stop_animation
      @solved = true
      @message = "Solved in #{@steps} steps." if @message.empty?
      invalidate
      return
    end
    @message = ''
    record_result(result)
    invalidate
  end

  def record_result(result)
    @steps += 1
    @bumps += 1 if result.bumped
    @timeouts += 1 if result.timed_out
    if result.moved
      @moves += 1
      @trail << [result.from.index, result.to.index]
    end
    if result.reached_goal
      was_retracing = @retracing
      stop_animation
      @solved = true
      @retracing = false
      @message = if was_retracing
                   "Retraced the learned route in #{@steps} steps!"
                 else
                   "Solved in #{@steps} steps! Press Trace to retrace."
                 end
    elsif result.timed_out
      stop_animation
      @retracing = false
      @message = 'Goal run timed out after 25 entries; back to exploring.'
    end
  end

  def stop_animation
    @running = false
  end

  # ---- editing ----

  def edit_mode=(mode)
    @edit_mode = mode
    @cursor = @start_cell.index if mode == START_MODE
    @cursor = @goal_cell.index if mode == GOAL_MODE
    @message = ''
    invalidate
  end

  def start_cell=(cell)
    stop_animation
    @start_cell = cell
    @cursor = cell.index
    @machine.start_explore(cell)
    @solved = false
    @retracing = false
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
    @trail = []
    @message = "Start set to #{cell}."
    invalidate
  end

  def goal_cell=(cell)
    stop_animation
    was_solved = @machine.status == SOLVED
    @goal_cell = cell
    @cursor = cell.index
    @machine.goal = cell
    if was_solved
      @machine.start_explore(@start_cell)
      @steps = 0
      @moves = 0
      @bumps = 0
      @timeouts = 0
      @trail = []
    end
    @solved = false
    @retracing = false
    @message = "Goal set to #{cell}."
    invalidate
  end

  def toggle_wall_at(cell, direction)
    stop_animation
    @machine.toggle_wall(cell, direction)
    @message = ''
    invalidate
  end

  def move_cursor(across, down)
    row = ((@cursor / GRID) + down).clamp(0, GRID - 1)
    col = ((@cursor % GRID) + across).clamp(0, GRID - 1)
    @cursor = (row * GRID) + col
    @message = ''
    invalidate
  end

  # ---- events ----

  def tick
    return unless @running

    now = Port.ticks
    return if now < @last_tick || now - @last_tick < STEP_TICKS

    @last_tick = now
    advance_autopilot
  end

  def key(event)
    case event.name
    when 'left', 'right', 'up', 'down' then arrow_key(event)
    when 'space', 's' then step_once
    when 'p' then toggle_run
    when 'enter' then enter_key
    when 't' then start_retrace
    when 'r' then reset_all
    when '1', '2', '3' then self.edit_mode = event.name.to_i - 1
    when 'tab' then self.edit_mode = (@edit_mode + (event.shift ? 2 : 1)) % 3
    end
  end

  def arrow_key(event)
    direction = ARROW_DIRS[event.name]
    return unless direction

    if event.shift && @edit_mode == WALL_MODE
      toggle_wall_at(TheseusCell.from_index(@cursor), direction)
    else
      move_cursor(COL_DELTA[direction], ROW_DELTA[direction])
    end
  end

  def enter_key
    if @edit_mode == START_MODE
      self.start_cell = TheseusCell.from_index(@cursor)
    elsif @edit_mode == GOAL_MODE
      self.goal_cell = TheseusCell.from_index(@cursor)
    else
      toggle_run
    end
  end

  def mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    case event.kind
    when 'move' then hover_at(event.x, event.y)
    when 'down' then press_at(event.x, event.y)
    when 'drag' then drag_at(event.x, event.y)
    when 'up' then @drag_wall = nil
    end
  end

  def clear_hover
    return if @hot_mode < 0 && @hot_action < 0 && @hot_cell < 0 && @hot_wall.nil?

    @hot_mode = -1
    @hot_action = -1
    @hot_cell = -1
    @hot_wall = nil
    invalidate
  end

  def hover_at(x, y)
    mode = mode_button_at(x, y)
    action = action_button_at(x, y)
    cell = cell_at(x, y)
    wall = @edit_mode == WALL_MODE ? wall_at(x, y) : nil
    hot_cell = @edit_mode == WALL_MODE ? -1 : cell
    return if mode == @hot_mode && action == @hot_action && hot_cell == @hot_cell && wall == @hot_wall

    @hot_mode = mode
    @hot_action = action
    @hot_cell = hot_cell
    @hot_wall = wall
    invalidate
  end

  def press_at(x, y)
    action = action_button_at(x, y)
    return activate_action(action) if action >= 0

    mode = mode_button_at(x, y)
    return self.edit_mode = mode if mode >= 0

    if @edit_mode == WALL_MODE
      wall = wall_at(x, y)
      return if wall.nil?

      @drag_wall = wall
      toggle_wall_at(TheseusCell.from_index(wall[0]), wall[1])
    else
      cell = cell_at(x, y)
      return if cell < 0

      if @edit_mode == START_MODE
        self.start_cell = TheseusCell.from_index(cell)
      else
        self.goal_cell = TheseusCell.from_index(cell)
      end
    end
  end

  def drag_at(x, y)
    return unless @edit_mode == WALL_MODE

    wall = wall_at(x, y)
    return if wall.nil? || wall == @drag_wall

    @drag_wall = wall
    toggle_wall_at(TheseusCell.from_index(wall[0]), wall[1])
  end

  def activate_action(index)
    case index
    when 0 then step_once
    when 1 then toggle_run
    when 2 then start_retrace
    else reset_all
    end
  end
end
