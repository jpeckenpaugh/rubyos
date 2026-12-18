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

require_relative '../lib/clipboard'
require_relative '../lib/start_screen'
require_relative 'theseus_about_images'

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

require_relative 'theseus_mazes'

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
  MOVE_TICKS = 12
  SOLVE_PULSE_TICKS = 120
  DEFAULT_MAZE = TheseusMazes::DEFAULT_MAZE
  OPTION_BUTTON_COUNT = 4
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
  def option_button_h = compact? ? 16 : 26
  def mode_button_w = [((width - (2 * margin)) - (2 * gap)) / 3, 20].max.clamp(20, 110)
  def action_button_w = [((width - (2 * margin)) - (3 * gap)) / 4, 20].max.clamp(20, 100)
  def option_button_w = [((width - (2 * margin)) - (3 * gap)) / 4, 20].max
  def mode_y = compact? ? 20 : 54
  def option_y = mode_y + mode_button_h + (compact? ? 2 : 6)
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

  def option_button_rect(index)
    total = (option_button_w * 4) + (gap * 3)
    x = ((width - total) / 2) + (index * (option_button_w + gap))
    [x, option_y, option_button_w, option_button_h]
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

  def option_button_at(x, y)
    index = 0
    while index < 4
      return index if UI.inside?(option_button_rect(index), x, y)

      index += 1
    end
    -1
  end

  def about_button_w = compact? ? 42 : 54
  def about_button_h = compact? ? 18 : 22

  def about_button_rect
    [width - margin - about_button_w, compact? ? 2 : 10, about_button_w, about_button_h]
  end

  def about_button_at?(x, y) = UI.inside?(about_button_rect, x, y)

  def board_top = option_y + option_button_h + (compact? ? 3 : 8)
  def board_bottom = compact? ? action_y - 3 : action_y - 8

  def board_side
    across = width - (2 * margin)
    down = board_bottom - board_top
    side = [across, down].min
    side < 25 ? 25 : side
  end

  def board_left = (width - board_side) / 2
  def board_y = board_top + [(board_bottom - board_top - board_side) / 2, 0].max
  def wall_thickness = [board_side / 110, 2].max.clamp(2, 4)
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

# UI-only tween clock for the mouse. Logic jumps between cells at once; the
# painter asks this for an integer 0..256 eased progress between cells.
class TheseusMotion
  include TheseusUi

  attr_reader :from, :to, :duration, :start_tick

  def initialize(duration = MOVE_TICKS)
    @duration = duration
    @from = 0
    @to = 0
    @start_tick = 0
    @paused_tick = -1
    @active = false
  end

  def active? = @active
  def paused? = @paused_tick >= 0

  def start(from, to, now)
    @from = from
    @to = to
    @start_tick = now
    @paused_tick = -1
    @active = true
  end

  def cancel
    @active = false
    @paused_tick = -1
  end

  def finish
    @active = false
    @paused_tick = -1
  end

  def pause(now)
    return if !@active || @paused_tick >= 0

    @paused_tick = now
  end

  def resume(now)
    return if @paused_tick < 0

    elapsed_pause = now - @paused_tick
    @start_tick += elapsed_pause if elapsed_pause > 0
    @paused_tick = -1
  end

  def done?(now)
    !@active || elapsed(now) >= @duration
  end

  # Ease-out quadratic, returning 0..256 so callers can stay in Integers.
  def progress(now)
    return 256 unless @active

    ticks = elapsed(now)
    return 0 if ticks <= 0
    return 256 if ticks >= @duration

    scaled = (ticks * 256) / @duration
    256 - (((256 - scaled) * (256 - scaled)) / 256)
  end

  private

  def elapsed(now)
    return now - @start_tick if @paused_tick < 0

    @paused_tick - @start_tick
  end
end

# Markers, mouse, wall previews and solved-goal feedback drawn over the maze.
module TheseusVisuals
  include TheseusRules
  include TheseusUi

  def draw_cell_markers(canvas)
    draw_start_marker(canvas, @start_cell.index)
    draw_goal_marker(canvas, @goal_cell.index)
  end

  def draw_start_marker(canvas, index)
    x = cell_x(index)
    y = cell_y(index)
    size = cell_size
    if size >= 18
      r = [size / 10, 3].max
      cx = x + r + 5
      cy = y + r + 5
      canvas.circle(cx, cy, r, Theme::BLUE)
      canvas.circle(cx, cy, [r - 2, 1].max, Gfx.mix(Theme::PANEL, Theme::BLUE, 0.35))
      canvas.circle(cx, cy, [r / 3, 1].max, Theme::TEXT)
      draw_marker_label(canvas, x + 4, y + size - 15, 'Start', Theme::BLUE) if size >= 44
    else
      r = [size / 8, 1].max
      canvas.circle(x + r + 1, y + r + 1, r, Theme::BLUE)
    end
  end

  def draw_goal_marker(canvas, index)
    x = cell_x(index)
    y = cell_y(index)
    size = cell_size
    if size >= 18
      draw_cheese_wedge(canvas, x, y, size)
      return unless size >= 44

      text_w = canvas.text_w('Goal', Gfx::SMALL)
      draw_marker_label(canvas, x + size - text_w - 4, y + size - 15, 'Goal', Theme::GREEN)
    else
      canvas.tri(x + size - 4, y + 1, x + size - 1, y + 1, x + size - 1, y + 4, Theme::YELLOW)
    end
  end

  def draw_cheese_wedge(canvas, x, y, size)
    w = [size / 4, 5].max
    cx = x + size - 7 - (w / 2)
    cy = y + 7 + (w / 2)
    canvas.tri(cx - w, cy + (w / 2), cx + w, cy + (w / 2), cx - w, cy - (w / 2), Theme::YELLOW)
    hole = [size / 22, 1].max
    hole_color = Gfx.mix(Theme::YELLOW, Theme::WINDOW, 0.55)
    canvas.circle(cx - (w / 4), cy + (w / 5), hole, hole_color)
    canvas.circle(cx + (w / 5), cy + (w / 3), [hole - 1, 1].max, hole_color)
    canvas.line(cx - w, cy + (w / 2), cx + w, cy + (w / 2), Gfx.mix(Theme::YELLOW, Theme::ORANGE, 0.45))
  end

  def draw_marker_label(canvas, x, y, label, color)
    canvas.text(x, y, label, Gfx.alpha(color, 215), Gfx::SMALL)
  end

  def mouse_center
    index = @machine.position.index
    cx = cell_cx(index)
    cy = cell_cy(index)
    return [cx, cy] unless @motion.active?

    from_x = cell_cx(@motion.from)
    from_y = cell_cy(@motion.from)
    to_x = cell_cx(@motion.to)
    to_y = cell_cy(@motion.to)
    progress = @motion.progress(Port.ticks)
    [from_x + (((to_x - from_x) * progress) / 256),
     from_y + (((to_y - from_y) * progress) / 256)]
  end

  def draw_mouse(canvas)
    cx, cy = mouse_center
    direction = @machine.heading
    dx = COL_DELTA[direction]
    dy = ROW_DELTA[direction]
    side_x = -dy
    side_y = dx
    size = cell_size
    r = [size / 6, 2].max
    dark = Gfx.mix(Theme.accent, Theme::WINDOW, 0.45)
    light = Gfx.mix(Theme.accent, Theme::TEXT, 0.50)
    draw_mouse_tail(canvas, cx, cy, dx, dy, side_x, side_y, size, light) if size >= 10
    draw_mouse_ears(canvas, cx, cy, dx, dy, side_x, side_y, r, light) if size >= 12
    canvas.circle(cx, cy, r + 1, dark) if size >= 12
    canvas.circle(cx, cy, r, Theme.accent)
    draw_mouse_arrow(canvas, cx, cy, dx, dy, side_x, side_y, r, size) if size >= 26
    draw_mouse_face(canvas, cx, cy, dx, dy, side_x, side_y, r, size, light)
  end

  def draw_mouse_tail(canvas, cx, cy, dx, dy, side_x, side_y, size, color)
    length = [size / 6, 3].max
    side = [size / 14, 1].max
    start_x = cx - (dx * 2)
    start_y = cy - (dy * 2)
    mid_x = cx - (dx * (2 + (length / 2))) + (side_x * side)
    mid_y = cy - (dy * (2 + (length / 2))) + (side_y * side)
    end_x = cx - (dx * (2 + length)) + (side_x * (side * 2))
    end_y = cy - (dy * (2 + length)) + (side_y * (side * 2))
    tail_color = Gfx.alpha(color, 210)
    canvas.line(start_x, start_y, mid_x, mid_y, tail_color)
    canvas.line(mid_x, mid_y, end_x, end_y, tail_color)
  end

  def draw_mouse_ears(canvas, cx, cy, dx, dy, side_x, side_y, r, color)
    ear_r = [r / 2, 1].max
    back = [r / 3, 1].max
    side = [r, 2].max
    ex = cx - (dx * back)
    ey = cy - (dy * back)
    canvas.circle(ex + (side_x * side), ey + (side_y * side), ear_r, color)
    canvas.circle(ex - (side_x * side), ey - (side_y * side), ear_r, color)
  end

  def draw_mouse_face(canvas, cx, cy, dx, dy, side_x, side_y, r, size, light)
    if size >= 26
      nose_r = [r / 3, 2].max
      canvas.circle(cx + (dx * (r + nose_r)), cy + (dy * (r + nose_r)), nose_r, light)
    else
      reach = [size / 4, 2].max
      half = [r / 2, 1].max
      bx = cx + (dx * r)
      by = cy + (dy * r)
      canvas.tri(cx + (dx * (r + reach)), cy + (dy * (r + reach)),
                 bx + (side_x * half), by + (side_y * half),
                 bx - (side_x * half), by - (side_y * half), light)
    end
    dark = Gfx.mix(Theme.accent, Theme::WINDOW, 0.45)
    draw_mouse_eyes(canvas, cx, cy, dx, dy, side_x, side_y, r, size, dark)
  end

  def draw_mouse_eyes(canvas, cx, cy, dx, dy, side_x, side_y, r, size, color)
    if size >= 16
      eye_r = [r / 4, 1].max
      forward = [r / 3, 1].max
      side = [r / 2, 2].max
      canvas.circle(cx + (dx * forward) + (side_x * side), cy + (dy * forward) + (side_y * side), eye_r, color)
      canvas.circle(cx + (dx * forward) - (side_x * side), cy + (dy * forward) - (side_y * side), eye_r, color)
    else
      offset = [r / 2, 1].max
      canvas.fill(cx + (dx * offset) + (side_x * offset), cy + (dy * offset) + (side_y * offset),
                  1, 1, Theme::WINDOW)
    end
  end

  def draw_mouse_arrow(canvas, cx, cy, dx, dy, side_x, side_y, r, size)
    nose_r = [r / 3, 2].max
    tip = [r + (size / 4), (size / 2) - 2].min
    base = r + nose_r + 2
    return if tip - base < 2

    half = [size / 14, 2].max
    tip_x = cx + (dx * tip)
    tip_y = cy + (dy * tip)
    base_x = cx + (dx * base)
    base_y = cy + (dy * base)
    canvas.tri(tip_x, tip_y, base_x + (side_x * half), base_y + (side_y * half),
               base_x - (side_x * half), base_y - (side_y * half), Theme::TEXT)
  end

  def draw_wall_preview(canvas, thickness)
    return unless @edit_mode == WALL_MODE && @hot_wall

    cell = @hot_wall[0]
    direction = @hot_wall[1]
    row = cell / GRID
    col = cell % GRID
    pad = compact? ? 2 : 5
    band = thickness + (pad * 2)
    if direction == EAST
      draw_v_wall(canvas, row, col + 1, band, Gfx.alpha(Theme::YELLOW, 70))
      draw_v_wall(canvas, row, col + 1, thickness + 2, Gfx.alpha(Theme::YELLOW, 185))
    else
      draw_h_wall(canvas, row + 1, col, band, Gfx.alpha(Theme::YELLOW, 70))
      draw_h_wall(canvas, row + 1, col, thickness + 2, Gfx.alpha(Theme::YELLOW, 185))
    end
  end

  def draw_goal_pulse(canvas)
    return unless @solved

    index = @goal_cell.index
    x = cell_x(index)
    y = cell_y(index)
    size = cell_size
    strength = solved_pulse_strength(Port.ticks)
    radius = [size / 6, 2].max
    canvas.rrect(x + 1, y + 1, size - 2, size - 2, radius, Gfx.alpha(Theme::GREEN, strength / 3))
    inset = [size / 10, 2].max
    canvas.rrect_line(x + inset, y + inset, size - (inset * 2), size - (inset * 2),
                      radius, Gfx.alpha(Theme::GREEN, strength))
  end

  def solved_pulse_strength(now)
    elapsed = now - @solved_tick
    return 160 if elapsed < 0 || elapsed >= SOLVE_PULSE_TICKS

    phase = ((elapsed % 40) * 256) / 40
    wave = 128 - (phase - 128).abs
    230 - ((wave * 110) / 128)
  end

  def solve_pulse_animating?(now)
    return false unless @solved

    elapsed = now - @solved_tick
    elapsed >= 0 && elapsed < SOLVE_PULSE_TICKS
  end
end

# Drawing the header, maze, trail, memory arrows, mouse, walls and controls.
module TheseusPainting
  include TheseusRules
  include TheseusUi

  def draw(canvas)
    if @start.open?
      @start.draw(canvas)
      @about.draw(canvas) if about_open?
      draw_about_button(canvas)
      return
    end
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_options(canvas)
    draw_board(canvas)
    draw_footer(canvas)
    return unless about_open?

    @about.draw(canvas)
    draw_about_button(canvas)
  end

  def draw_options(canvas)
    index = 0
    while index < 4
      x, y, w, h = option_button_rect(index)
      primary = index == 0 || (index == 3 && !TheseusSearch.historical?(@behavior))
      canvas.button(x, y, w, h, option_label(index), hot: @hot_option == index, primary: primary)
      index += 1
    end
  end

  def draw_header(canvas)
    room = [width - (2 * margin) - about_button_w - 6, 10].max
    if compact?
      UI.text_fit(canvas, margin, 4, status_text, room, status_color, Gfx::SMALL)
    else
      UI.text_fit(canvas, margin, 12, status_text, room, status_color, Gfx::BOLD)
      draw_stats(canvas)
    end
    EDIT_LABELS.each_with_index do |label, index|
      x, y, w, h = mode_button_rect(index)
      canvas.button(x, y, w, h, label, hot: @hot_mode == index, primary: @edit_mode == index)
      UI.focus_ring(canvas, x, y, w, h, 7) if @edit_mode == index
    end
    draw_about_button(canvas)
  end

  def draw_about_button(canvas)
    x, y, w, h = about_button_rect
    canvas.button(x, y, w, h, 'About', hot: @hot_about, primary: about_open?)
  end

  def draw_stats(canvas)
    stats = "Steps #{@steps}  •  Moves #{@moves}  •  Bumps #{@bumps}  •  " \
            "Mode #{TheseusRules.mode_name(@machine.mode)}  •  " \
            "Facing #{TheseusRules.direction_name(@machine.heading)}"
    UI.text_fit(canvas, margin, 33, stats, width - (2 * margin), Theme::DIM, Gfx::SMALL)
  end

  def status_text
    if @mode == Theseus::MODE_TWO_PLAYERS && @winner >= 0
      return "Player #{@winner + 1} wins! Press Reset to play again."
    end

    text = base_status_text
    return text unless @mode == Theseus::MODE_TWO_PLAYERS

    "Player #{@turn + 1}'s turn  •  #{text}"
  end

  def base_status_text
    return @message unless @message.empty?
    return "Solved in #{@steps} steps! Press Trace to retrace." if @solved

    if @retracing
      'Retracing the learned route...'
    elsif @running
      running_policy_text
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
    draw_goal_pulse(canvas)
    draw_cell_markers(canvas)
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
      color = Gfx.mix(color, Theme::YELLOW, 0.16) if index == @hot_cell
      canvas.fill(x + 1, y + 1, [cell_size - 2, 1].max, [cell_size - 2, 1].max, color)
      index += 1
    end
  end

  def draw_trail(canvas)
    color = @retracing ? Theme::YELLOW : Theme::BLUE
    count = @trail.size
    index = 0
    while index < count
      segment = @trail[index]
      alpha = 60 + ((150 * (index + 1)) / count)
      x0 = cell_cx(segment[0])
      y0 = cell_cy(segment[0])
      x1 = cell_cx(segment[1])
      y1 = cell_cy(segment[1])
      canvas.line(x0, y0, x1, y1, Gfx.alpha(color, alpha))
      canvas.line(x0 + 1, y0 + 1, x1 + 1, y1 + 1, Gfx.alpha(color, alpha / 2))
      index += 1
    end
  end

  def draw_memory_arrows(canvas)
    return if cell_size < 18

    font = cell_size >= 34 ? Gfx::UI : Gfx::SMALL
    route = trail_cells_mask
    current = @machine.position.index
    index = 0
    while index < N_CELLS
      direction = @machine.memory[index]
      x = cell_x(index)
      y = cell_y(index)
      color = memory_arrow_color(index, current, route)
      canvas.text_center(x, y, cell_size, cell_size, ARROWS[direction], color, font)
      index += 1
    end
  end

  def trail_cells_mask
    mask = 1 << @start_cell.index
    @trail.each do |segment|
      mask |= (1 << segment[0]) | (1 << segment[1])
    end
    mask
  end

  def memory_arrow_color(index, current, route)
    return Gfx.alpha(@retracing ? Theme::YELLOW : Theme::TEXT, 245) if index == current

    if ((route >> index) & 1) == 1
      base = @retracing ? Theme::YELLOW : Theme::BLUE
      return Gfx.alpha(Gfx.mix(base, Theme::TEXT, 0.35), 220)
    end

    Gfx.alpha(Theme::DIM, cell_size >= 34 ? 150 : 115)
  end

  def draw_walls(canvas)
    thickness = wall_thickness
    draw_wall_preview(canvas, thickness)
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
    hint2 = 'S step • P run • T trace • R reset • G random • M maze • D diff • B search • A about'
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

# The About overlay of Theseus: historical notes, two embedded source
# photographs with credits, two external link rows and scrolling. Theseus
# routes all input here while it is open, and pauses its own autopilot.
class TheseusAboutPanel
  TITLE = 'About Theseus'.freeze
  LINK_LABELS = ['Explore more…', 'Source on GitHub'].freeze
  LINK_URLS = ['https://theseus.livive.net/',
               'https://github.com/jpeckenpaugh/theseus-livive-net'].freeze
  SHANNON_CAPTION = 'Claude Shannon with the open case of Theseus, 1952 — via theseus.livive.net'.freeze
  MOUSE_CAPTION = 'The wheeled magnetic mouse with copper whiskers — via theseus.livive.net'.freeze
  CREDIT_NOTE = 'Photographs via theseus.livive.net; archival sources and credits are listed there.'.freeze
  LINK_INTRO = 'Read more about the history and the project behind it:'.freeze
  LINK_NOTE = 'In the browser, links open in a new tab; elsewhere the link is copied to the clipboard.'.freeze
  KEY_NOTE = 'Tab or ← → choose a link • Enter/Space opens • ↑↓ PgUp PgDn scroll • A/Esc closes'.freeze
  SECTIONS = [
    ['Bell Labs · 1950',
     'Claude Shannon built Theseus at Bell Labs in 1950: a relay-memory maze-solving mouse, ' \
     'later nicknamed “Mighty Mouse”. It learned a reconfigurable 5×5 aluminum maze with about ' \
     '40 wall slots.'],
    ['How it worked',
     'The mouse was a passive wooden body carrying a bar magnet, rolling on three brass wheels ' \
     'with copper-whisker feelers. An underfloor carriage steered it with an electromagnet; reed ' \
     'switches beneath each square told it where it was.'],
    ['Relay memory and strategy',
     'About 75 telephone relays and a stepping switch stored the route: two relays per square ' \
     'held the direction of the last exit, a 2-bit memory. Explore mode tries turning from memory ' \
     'without immediate backtracking; Goal mode follows memory and falls back to exploring after ' \
     '24 moves without reaching the goal. A first solve took minutes; a learned run took seconds.'],
    ['Reconstruction',
     'Shannon presented the mouse at the 1951 Macy Conference; it appeared in the 1952 Bell Labs ' \
     'film and Popular Science. This app is a modern reconstruction from ldlt-theseus rules, not ' \
     'the physical 1950 apparatus.']
  ].freeze

  attr_reader :scroll, :max_scroll, :focus, :hot, :status, :link_rects, :body_h

  def initialize(app)
    @app = app
    @open = false
    @scroll = 0
    @max_scroll = 0
    @focus = 0
    @hot = -1
    @status = ''
    @body_h = 40
    @link_rects = [[0, 0, 0, 0], [0, 0, 0, 0]]
  end

  def open? = @open

  def open
    @open = true
    @scroll = 0
    @focus = 0
    @hot = -1
    @status = ''
    @link_rects = [[0, 0, 0, 0], [0, 0, 0, 0]]
    @app.invalidate
  end

  def close
    @open = false
    @scroll = 0
    @hot = -1
    @status = ''
    @link_rects = [[0, 0, 0, 0], [0, 0, 0, 0]]
    @app.invalidate
  end

  def status=(text)
    @status = text.to_s
    @app.invalidate
  end

  def compact? = @app.compact?
  def panel_pad = compact? ? 6 : 14
  def title_h = compact? ? 16 : 28
  def line_h = compact? ? 13 : 15
  def heading_h = compact? ? 13 : 18
  def gap = compact? ? 5 : 9
  def scrollbar_w = compact? ? 6 : 8
  def scroll_unit = compact? ? 18 : 28
  def wheel_step = compact? ? 24 : 44

  def panel_rect
    pad = compact? ? 6 : 16
    w = [@app.width - (2 * pad), 500].min.clamp(1, @app.width)
    h = [@app.height - (2 * pad), 520].min.clamp(1, @app.height)
    [(@app.width - w) / 2, (@app.height - h) / 2, w, h]
  end

  def body_w
    room = panel_rect[2] - (2 * panel_pad) - scrollbar_w
    room < 20 ? 20 : room
  end

  # ---- input ----

  def link_at(x, y)
    index = 0
    while index < @link_rects.size
      return index if UI.inside?(@link_rects[index], x, y)

      index += 1
    end
    -1
  end

  def hover(x, y, over_button)
    hot = over_button ? -1 : link_at(x, y)
    return if hot == @hot

    @hot = hot
    @app.invalidate
  end

  def clear_hover
    return if @hot < 0

    @hot = -1
    @app.invalidate
  end

  def focus_link(index)
    return if index == @focus

    @focus = index
    @app.invalidate
  end

  def move_focus(step)
    focus_link((@focus + step) % LINK_LABELS.size)
  end

  def scroll_by(delta)
    target = (@scroll + delta).clamp(0, @max_scroll)
    return if target == @scroll

    @scroll = target
    @app.invalidate
  end

  def key(event)
    case event.name
    when 'tab' then move_focus(event.shift ? -1 : 1)
    when 'right' then move_focus(1)
    when 'left' then move_focus(-1)
    when 'down' then scroll_by(scroll_unit)
    when 'up' then scroll_by(-scroll_unit)
    when 'pgdn', 'pagedown' then scroll_by([@body_h, scroll_unit].max)
    when 'pgup', 'pageup' then scroll_by(-[@body_h, scroll_unit].max)
    when 'home' then scroll_by(-@scroll)
    when 'end' then scroll_by(@max_scroll)
    when 'enter', 'space' then @app.activate_about_link(@focus)
    when '1' then @app.activate_about_link(0)
    when '2' then @app.activate_about_link(1)
    end
  end

  # ---- drawing ----

  def draw(canvas)
    canvas.fill(0, 0, @app.width, @app.height, 0x99000000)
    x, y, w, h = panel_rect
    canvas.shadow(x, y, w, h, 12, 18, 140)
    canvas.rrect(x, y, w, h, 12, Theme::PANEL)
    canvas.rrect_line(x, y, w, h, 12, 0x30FFFFFF)
    draw_title(canvas, x, y, w)
    draw_body(canvas, x, y, w, h)
  end

  def draw_title(canvas, x, y, w)
    tx = x + panel_pad
    ty = y + panel_pad
    font = compact? ? Gfx::SMALL : Gfx::BOLD
    hint = compact? ? '' : 'A / Esc to close'
    hint_w = hint.empty? ? 0 : canvas.text_w(hint, Gfx::SMALL) + 8
    UI.text_fit(canvas, tx, ty, TITLE, [w - (2 * panel_pad) - hint_w, 10].max, Theme::TEXT, font)
    return if hint.empty?

    canvas.text(x + w - panel_pad - canvas.text_w(hint, Gfx::SMALL), ty + 1, hint, Theme::DIM, Gfx::SMALL)
  end

  def draw_body(canvas, x, y, w, h)
    inner_x = x + panel_pad
    inner_w = w - (2 * panel_pad)
    top = y + panel_pad + title_h
    bottom = y + h - panel_pad
    status_lines = @status.empty? ? [] : wrap_lines(canvas, @status, body_w, Gfx::SMALL)
    footer = status_lines.empty? ? 0 : (status_lines.size * line_h) + 5
    room_h = bottom - footer - top
    @body_h = room_h < 20 ? 20 : room_h
    content_h = flow_content(canvas, inner_x, top, body_w, false)
    @max_scroll = [content_h - @body_h, 0].max
    @scroll = @scroll.clamp(0, @max_scroll)
    @link_rects = [[0, 0, 0, 0], [0, 0, 0, 0]]
    canvas.clip(inner_x, top, inner_w, @body_h)
    flow_content(canvas, inner_x, top - @scroll, body_w, true)
    canvas.noclip
    UI.scrollbar(canvas, inner_x, top, inner_w, @body_h, @scroll, @body_h, [content_h, 1].max)
    draw_status(canvas, inner_x, bottom - footer, status_lines)
  end

  def draw_status(canvas, left, top, lines)
    return if lines.empty?

    index = 0
    while index < lines.size
      UI.text_fit(canvas, left, top + (index * line_h), lines[index], body_w, Theme::GREEN, Gfx::SMALL)
      index += 1
    end
  end

  # Draws (or just measures, when draw is false) the whole scrollable body,
  # top at y, and answers how tall it is.
  def flow_content(canvas, left, y, room, draw)
    top = y
    y = flow_section(canvas, left, y, room, SECTIONS[0], draw)
    y = flow_images(canvas, left, y, room, draw)
    y = flow_paragraph(canvas, left, y, room, CREDIT_NOTE, Theme::FAINT, draw)
    y += gap
    index = 1
    while index < SECTIONS.size
      y = flow_section(canvas, left, y, room, SECTIONS[index], draw)
      index += 1
    end
    y = flow_paragraph(canvas, left, y, room, LINK_INTRO, Theme::TEXT, draw)
    y = flow_links(canvas, left, y, room, draw)
    y = flow_paragraph(canvas, left, y, room, LINK_NOTE, Theme::FAINT, draw)
    y = flow_paragraph(canvas, left, y, room, KEY_NOTE, Theme::FAINT, draw)
    y - top
  end

  def flow_section(canvas, left, y, room, section, draw)
    y = flow_heading(canvas, left, y, room, section[0], draw)
    y = flow_paragraph(canvas, left, y, room, section[1], Theme::DIM, draw)
    y + gap
  end

  def flow_heading(canvas, left, y, room, text, draw)
    font = compact? ? Gfx::SMALL : Gfx::BOLD
    lines = wrap_lines(canvas, text, room, font)
    draw_lines(canvas, left, y, lines, heading_h, Theme::TEXT, font) if draw
    y + (lines.size * heading_h) + 1
  end

  def flow_paragraph(canvas, left, y, room, text, color, draw)
    lines = wrap_lines(canvas, text, room, Gfx::SMALL)
    draw_lines(canvas, left, y, lines, line_h, color, Gfx::SMALL) if draw
    y + (lines.size * line_h)
  end

  def draw_lines(canvas, left, top, lines, step, color, font)
    index = 0
    while index < lines.size
      canvas.text(left, top + (index * step), lines[index], color, font)
      index += 1
    end
  end

  def flow_images(canvas, left, y, room, draw)
    if room >= 320
      col_gap = 10
      card_w = (room - col_gap) / 2
      first = flow_image_card(canvas, left, y, card_w, 0, draw)
      second = flow_image_card(canvas, left + card_w + col_gap, y, card_w, 1, draw)
      y + [first, second].max
    else
      y = flow_image_card(canvas, left, y, room, 0, draw)
      y += gap
      flow_image_card(canvas, left, y, room, 1, draw)
    end
  end

  def flow_image_card(canvas, x, y, card_w, index, draw)
    pad = compact? ? 5 : 8
    caption = index == 0 ? SHANNON_CAPTION : MOUSE_CAPTION
    room = [card_w - (2 * pad), 20].max
    lines = wrap_lines(canvas, caption, room, Gfx::SMALL)
    limit = compact? ? 96 : TheseusAboutImages::WIDTH
    img_w = [limit, room].min
    img_w = 16 if img_w < 16
    img_h = [(img_w * TheseusAboutImages::HEIGHT) / TheseusAboutImages::WIDTH, 1].max
    card_h = pad + img_h + 4 + (lines.size * line_h) + pad
    draw_image_card(canvas, x, y, card_w, card_h, img_w, img_h, lines, index) if draw
    card_h
  end

  def draw_image_card(canvas, x, y, card_w, card_h, img_w, img_h, lines, index)
    pad = compact? ? 5 : 8
    radius = compact? ? 6 : 9
    canvas.rrect(x, y, card_w, card_h, radius, Theme::FIELD)
    canvas.rrect_line(x, y, card_w, card_h, radius, Theme::BORDER)
    image = index == 0 ? TheseusAboutImages.shannon : TheseusAboutImages.mouse
    ix = x + ((card_w - img_w) / 2)
    iy = y + pad
    if img_w == TheseusAboutImages::WIDTH && img_h == TheseusAboutImages::HEIGHT
      canvas.draw(image, ix, iy)
    else
      canvas.scale(image, ix, iy, img_w, img_h)
    end
    ty = iy + img_h + 4
    row = 0
    while row < lines.size
      canvas.text(x + pad, ty + (row * line_h), lines[row], Theme::DIM, Gfx::SMALL)
      row += 1
    end
  end

  def flow_links(canvas, left, y, room, draw)
    row_h = compact? ? 26 : 34
    index = 0
    while index < LINK_LABELS.size
      if draw
        @link_rects[index] = [left, y, room, row_h]
        draw_link_row(canvas, left, y, room, row_h, index)
      end
      y += row_h + 4
      y = flow_paragraph(canvas, left + 2, y, room - 4, LINK_URLS[index], Theme::FAINT, draw)
      y += gap + 2
      index += 1
    end
    y
  end

  def draw_link_row(canvas, x, y, w, h, index)
    radius = compact? ? 6 : 8
    focused = @focus == index
    hot = @hot == index
    fill = Theme::FIELD
    fill = Gfx.mix(fill, 0xFFFFFFFF, 0.10) if hot
    fill = Gfx.mix(fill, Theme.accent, 0.16) if focused && !hot
    canvas.rrect(x, y, w, h, radius, fill)
    border = if focused
               Theme.accent
             elsif hot
               Gfx.mix(Theme::BORDER, Theme::TEXT, 0.35)
             else
               Theme::BORDER
             end
    canvas.rrect_line(x, y, w, h, radius, border)
    UI.focus_ring(canvas, x, y, w, h, radius) if focused
    font = compact? ? Gfx::SMALL : Gfx::BOLD
    label = "#{index + 1}  #{LINK_LABELS[index]}  ↗"
    ty = y + ((h - (compact? ? 13 : 17)) / 2)
    UI.text_fit(canvas, x + (compact? ? 8 : 12), ty, label, w - 24, Theme::TEXT, font)
  end

  # UI.wrap_to breaks at spaces only; this also splits a long word (a URL)
  # so nothing is ever wider than room.
  def wrap_lines(canvas, text, room, font)
    wrapped = UI.wrap_to(canvas, text, room, font)
    lines = []
    index = 0
    while index < wrapped.size
      row = wrapped[index]
      if canvas.text_w(row, font) <= room
        lines << row
      else
        split_long_row(canvas, row, room, font, lines)
      end
      index += 1
    end
    lines
  end

  def split_long_row(canvas, row, room, font, lines)
    rest = row
    while rest.length > 1 && canvas.text_w(rest, font) > room
      cut = 1
      cut += 1 while cut < rest.length && canvas.text_w(rest[0, cut + 1], font) <= room
      lines << rest[0, cut]
      rest = rest[cut, rest.length - cut]
    end
    lines << rest unless rest.empty?
  end
end

class Theseus < App
  MODE_COMPUTER = 1
  MODE_TWO_PLAYERS = 2
  include TheseusRules
  include TheseusUi
  include TheseusGeometry
  include TheseusVisuals
  include TheseusPainting
  include TheseusOptions

  attr_reader :machine, :start_cell, :goal_cell, :edit_mode, :cursor, :running, :retracing, :solved,
              :hot_mode, :hot_action, :hot_cell, :hot_wall, :hot_about, :about, :mode, :turn, :winner,
              :layout_index, :layout_random, :difficulty, :behavior, :hot_option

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
    @motion = TheseusMotion.new
    @solved_tick = 0
    @focused = true
    @about = TheseusAboutPanel.new(self)
    @about_resume = false
    @hot_about = false
    @mode = MODE_COMPUTER
    @turn = 0
    @winner = -1
    init_theseus_options
    @start = StartScreen.new(self, 'Guide the mouse through the maze')
  end

  def start_open? = @start.open?

  def start_game(players)
    @mode = players == 2 ? MODE_TWO_PLAYERS : MODE_COMPUTER
    reset_all
    @message = ''
    @start.close
    invalidate
  end

  # ---- about overlay ----

  def about_open? = @about.open?

  def open_about
    return if @about.open?

    @drag_wall = nil
    clear_hover
    @about_resume = @running
    @running = false
    @about.open
  end

  def close_about
    return unless @about.open?

    @about.close
    @running = @about_resume
    @about_resume = false
    @hot_about = false
    @last_tick = Port.ticks
    invalidate
  end

  def toggle_about
    @about.open? ? close_about : open_about
  end

  def activate_about_link(index)
    return if index < 0 || index >= TheseusAboutPanel::LINK_URLS.size

    @about.status = open_external_link(TheseusAboutPanel::LINK_URLS[index]).to_s
    invalidate
  end

  def open_external_link(url)
    if defined?(RubyOS)
      RubyOS.open_url(url)
    else
      Clipboard.text = url
      "Link copied: #{url}"
    end
  end

  def about_mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      @about.clear_hover
      clear_about_hover
      return
    end
    case event.kind
    when 'move' then about_hover(event.x, event.y)
    when 'wheel' then @about.scroll_by(event.wheel * @about.wheel_step)
    when 'down' then about_press(event.x, event.y)
    end
  end

  def about_hover(x, y)
    hot_button = about_button_at?(x, y)
    if hot_button != @hot_about
      @hot_about = hot_button
      invalidate
    end
    @about.hover(x, y, hot_button)
  end

  def clear_about_hover
    return unless @hot_about

    @hot_about = false
    invalidate
  end

  def about_press(x, y)
    if about_button_at?(x, y)
      close_about
      return
    end
    link = @about.link_at(x, y)
    if link >= 0
      @about.focus_link(link)
      activate_about_link(link)
    elsif !UI.inside?(@about.panel_rect, x, y)
      close_about
    end
  end

  # ---- actions ----

  def step_once
    stop_animation
    cancel_motion
    advance_autopilot
  end

  def toggle_run
    if @running
      @running = false
    else
      @motion.cancel
      @message = ''
      @running = true
      @retracing = false if @machine.status == SOLVED
      @last_tick = Port.ticks
    end
    invalidate
  end

  def start_retrace
    stop_animation
    cancel_motion
    @winner = -1
    @machine.start_goal_run(@start_cell)
    @retracing = true
    @running = true
    @solved = false
    @solved_tick = 0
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
    cancel_motion
    @winner = -1
    @turn = 0
    @rng = TheseusRng.new(@random_seed)
    @machine.reset_memory(EAST)
    @machine.start_explore(@start_cell)
    @solved = false
    @solved_tick = 0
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
    result = policy_step
    if result.nil?
      stop_animation
      @solved = true
      @solved_tick = Port.ticks if @solved_tick == 0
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
      @motion.start(result.from.index, result.to.index, Port.ticks)
    end
    if result.reached_goal
      @winner = @turn if @mode == MODE_TWO_PLAYERS
      was_retracing = @retracing
      stop_animation
      @solved = true
      @solved_tick = Port.ticks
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
    @turn = 1 - @turn if @mode == MODE_TWO_PLAYERS && @winner < 0
  end

  def stop_animation
    @running = false
  end

  def cancel_motion
    @motion.cancel
  end

  # ---- editing ----

  def edit_mode=(mode)
    @edit_mode = mode
    @cursor = @start_cell.index if mode == START_MODE
    @cursor = @goal_cell.index if mode == GOAL_MODE
    @hot_wall = nil
    @hot_cell = -1
    @drag_wall = nil
    cancel_motion
    @message = ''
    invalidate
  end

  def start_cell=(cell)
    stop_animation
    cancel_motion
    @start_cell = cell
    @cursor = cell.index
    @machine.start_explore(cell)
    @solved = false
    @solved_tick = 0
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
    cancel_motion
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
    @solved_tick = 0
    @retracing = false
    @message = "Goal set to #{cell}."
    invalidate
  end

  def toggle_wall_at(cell, direction)
    stop_animation
    cancel_motion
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

  def window_focused?
    return true unless defined?(RubyOS)

    RubyOS.wm.focused == window
  end

  def tick
    return if @start.open?

    now = Port.ticks
    update_focus(now)
    return unless @focused

    invalidate if motion_redraw?(now) || solve_pulse_animating?(now)
    return if @about.open?
    return unless @running
    return if now < @last_tick || now - @last_tick < STEP_TICKS

    @last_tick = now
    advance_autopilot
  end

  def update_focus(now)
    focused = window_focused?
    return if focused == @focused

    @focused = focused
    if focused
      @motion.resume(now)
      @last_tick = now
      invalidate
    else
      @motion.pause(now)
    end
  end

  def motion_redraw?(now)
    return false unless @motion.active?

    @motion.finish if @motion.done?(now)
    true
  end

  def key(event)
    if @about.open?
      about_key(event)
      return
    end
    if @start.open?
      if %w[a A].include?(event.name)
        open_about
      else
        @start.key(event)
      end
      return
    end
    return if option_key?(event)

    case event.name
    when 'a', 'A' then open_about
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

  def about_key(event)
    case event.name
    when 'esc', 'escape', 'a', 'A' then close_about
    else @about.key(event)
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
    if @about.open?
      about_mouse(event)
      return
    end
    if @start.open?
      title_mouse(event)
      return
    end
    if event.kind == 'down' && about_button_at?(event.x, event.y)
      open_about
      return
    end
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

  def title_mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      @start.mouse(event)
      return
    end
    about = about_button_at?(event.x, event.y)
    if about != @hot_about
      @hot_about = about
      invalidate
    end
    if about
      @start.clear_hover
      open_about if event.kind == 'down'
      return
    end
    @start.mouse(event)
  end

  def clear_hover
    return if @hot_mode < 0 && @hot_action < 0 && @hot_cell < 0 && @hot_wall.nil? &&
              !@hot_about && @hot_option < 0

    @hot_mode = -1
    @hot_action = -1
    @hot_option = -1
    @hot_cell = -1
    @hot_wall = nil
    @hot_about = false
    invalidate
  end

  def hover_at(x, y)
    about = about_button_at?(x, y)
    option = about ? -1 : option_button_at(x, y)
    mode = about ? -1 : mode_button_at(x, y)
    action = about ? -1 : action_button_at(x, y)
    cell = about ? -1 : cell_at(x, y)
    wall = @edit_mode == WALL_MODE && !about ? wall_at(x, y) : nil
    hot_cell = @edit_mode == WALL_MODE || about ? -1 : cell
    return if mode == @hot_mode && action == @hot_action && option == @hot_option &&
              hot_cell == @hot_cell && wall == @hot_wall && about == @hot_about

    @hot_mode = mode
    @hot_action = action
    @hot_option = option
    @hot_cell = hot_cell
    @hot_wall = wall
    @hot_about = about
    invalidate
  end

  def press_at(x, y)
    return open_about if about_button_at?(x, y)

    option = option_button_at(x, y)
    return activate_option(option) if option >= 0

    action = action_button_at(x, y)
    return activate_action(action) if action >= 0

    mode = mode_button_at(x, y)
    return self.edit_mode = mode if mode >= 0

    if @edit_mode == WALL_MODE
      wall = wall_at(x, y)
      return if wall.nil?

      @drag_wall = wall
      @hot_wall = wall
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
    if wall != @hot_wall
      @hot_wall = wall
      invalidate
    end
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
