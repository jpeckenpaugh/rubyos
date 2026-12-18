# Tests of Theseus (apps/theseus.rb) on Ruby 3.4:
#   ruby test/theseus_test.rb
# The rule tests mirror ldlt-theseus 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'
require_relative '../lib/clipboard'

class App
  attr_accessor :window, :force_width, :force_height

  def initialize = nil
  def invalidate = nil
  def width = @force_width || 520
  def height = @force_height || 560
end

module Port
  def self.ticks = @ticks || 0

  def self.ticks=(value)
    @ticks = value
  end
end

module UI
  FOCUS = 0xFF4C9AFF

  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end

  def self.text_fit(canvas, x, y, text, room, color, font = Gfx::UI)
    drawn = text
    if canvas.text_w(drawn, font) > room
      drawn = drawn[0, [drawn.length - 1, 0].max]
      drawn = drawn[0, [drawn.length - 1, 0].max] while drawn.length > 1 && canvas.text_w("#{drawn}…", font) > room
      drawn = "#{drawn}…"
    end
    canvas.text(x, y, drawn, color, font)
  end

  def self.wrap_to(canvas, text, room, font = Gfx::UI)
    lines = []
    line = +''
    text.split.each do |word|
      longer = line.empty? ? word : "#{line} #{word}"
      if canvas.text_w(longer, font) > room && !line.empty?
        lines << line
        line = word
      else
        line = longer
      end
    end
    lines << line unless line.empty?
    lines
  end

  def self.focus_ring(canvas, x, y, w, h, radius)
    canvas.rrect_line(x - 2, y - 2, w + 4, h + 4, radius + 2, Theme::BLUE)
  end

  def self.scrollbar(canvas, x, y, w, h, _first, shown, total)
    return if total <= shown || h < 24

    canvas.rrect(x + w - 8, y + 4, 4, 20, 2, 0x50FFFFFF)
  end
end

module Gfx
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4

  def self.mix(from, to, amount)
    weight = (amount * 256).round
    keep = 256 - weight
    red_blue = ((((from & 0xFF00FF) * keep) + ((to & 0xFF00FF) * weight)) >> 8) & 0xFF00FF
    green = ((((from >> 8) & 0xFF00FF) * keep) + (((to >> 8) & 0xFF00FF) * weight)) & 0xFF00FF00
    red_blue | green
  end

  def self.alpha(color, alpha)
    (color & 0xFFFFFF) | ((alpha & 0xFF) << 24)
  end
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
  TITLE_OFF = 0xFF20212B

  def self.accent = ACCENT
end

# only the pixels matter for the lazily decoded embedded images
class Canvas
  attr_reader :w, :h, :px

  def initialize(w, h, _color = 0)
    @w = w
    @h = h
    @px = Array.new(w * h, 0)
  end
end

class FakeCanvas
  attr_reader :calls

  def initialize
    @calls = []
  end

  def clear(color) = record(:clear, color)
  def text(x, y, str, color, font) = record(:text, x, y, str, color, font)
  def text_w(str, _font) = str.length * 6
  def rrect(x, y, w, h, radius, color) = record(:rrect, x, y, w, h, radius, color)
  def rrect_line(x, y, w, h, radius, color) = record(:rrect_line, x, y, w, h, radius, color)
  def circle(cx, cy, radius, color) = record(:circle, cx, cy, radius, color)
  def tri(x0, y0, x1, y1, x2, y2, color) = record(:tri, x0, y0, x1, y1, x2, y2, color)
  def line(x0, y0, x1, y1, color) = record(:line, x0, y0, x1, y1, color)
  def fill(x, y, w, h, color) = record(:fill, x, y, w, h, color)
  def shadow(x, y, w, h, radius, size, alpha) = record(:shadow, x, y, w, h, radius, size, alpha)
  def clip(x, y, w, h) = record(:clip, x, y, w, h)
  def noclip = record(:noclip)
  def draw(src, x, y) = record(:draw, src, x, y)
  def scale(src, x, y, w, h) = record(:scale, src, x, y, w, h)

  def text_center(x, y, w, h, str, color, font)
    record(:text_center, x, y, w, h, str, color, font)
  end

  def button(x, y, w, h, label, hot: false, primary: false)
    record(:button, x, y, w, h, label, hot, primary)
  end

  def texts
    @calls.filter_map do |name, args|
      case name
      when :text then args[2]
      when :text_center then args[4]
      end
    end
  end

  def draw_calls
    @calls.select do |name, _args|
      case name
      when :draw, :scale then true
      else false
      end
    end
  end

  private

  def record(name, *args)
    @calls << [name, args]
  end
end

require_relative '../apps/theseus'

KeyStub = Struct.new(:name, :char, :shift)
MouseStub = Struct.new(:kind, :x, :y)
WheelStub = Struct.new(:kind, :x, :y, :wheel)

module TheseusTestSupport
  R = TheseusRules
  N = R::NORTH
  E = R::EAST
  S = R::SOUTH
  W = R::WEST

  def cell(row, col) = TheseusCell.new(row, col)

  def new_app(players = 1)
    app = Theseus.new
    app.start_game(players)
    app.instance_variable_set(:@message, '')
    app
  end

  def key(name, char = name, shift: false)
    KeyStub.new(name, char, shift)
  end
end

class TheseusTest < Minitest::Test
  include TheseusTestSupport

  VIDEO1 = <<~MAZE.freeze
    +--+--+--+--+--+
    |              |
    +  +--+--+  +  +
    |     |     |  |
    +--+  +--+  +  +
    |     |  |  |  |
    +  +--+  +--+  +
    |  |        |  |
    +  +--+  +--+--+
    |              |
    +--+--+--+--+--+
  MAZE

  def open_machine
    TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(4, 4))
  end

  def snapshot(machine)
    [machine.maze.horizontal_mask, machine.maze.vertical_mask, machine.memory.dup,
     machine.position.index, machine.heading, machine.goal.index, machine.mode, machine.entry,
     machine.entry_lock, machine.just_entered, machine.goal_moves, machine.run_moves,
     machine.status, machine.turn]
  end

  def wall_cells(maze)
    cells = []
    R::DIRECTIONS.each do |direction|
      25.times do |index|
        current = TheseusCell.from_index(index)
        cells << [index, direction] if maze.wall?(current, direction)
      end
    end
    cells
  end

  # ---- directions and cells ----

  def test_direction_order_opposites_and_turns
    assert_equal [0, 1, 2, 3], R::DIRECTIONS
    [N, E, S, W].each do |direction|
      assert_equal direction, R.opposite(R.opposite(direction))
      quarter = R.turn(direction, R::CLOCKWISE)
      half = R.turn(quarter, R::CLOCKWISE)
      three = R.turn(half, R::CLOCKWISE)
      assert_equal direction, R.turn(three, R::CLOCKWISE)
      left = R.turn(direction, R::COUNTER_CLOCKWISE)
      assert_equal direction, R.turn(left, R::CLOCKWISE)
      assert_equal three, left
    end
    dirs = [N, E, S, W]
    clockwise = dirs.map { |d| R.turn(d, R::CLOCKWISE) }
    counter = dirs.map { |d| R.turn(d, R::COUNTER_CLOCKWISE) }
    opposites = dirs.map { |d| R.opposite(d) }
    names = dirs.map { |d| R.direction_name(d) }
    assert_equal [E, S, W, N], clockwise
    assert_equal [W, N, E, S], counter
    assert_equal [S, W, N, E], opposites
    assert_equal %w[N E S W], names
  end

  def test_cell_indexing_and_neighbors
    middle = cell(2, 2)
    assert_equal 12, middle.index
    assert_equal [2, 2], [middle.row, middle.col]
    assert_equal cell(1, 2), middle.neighbor(N)
    assert_equal cell(2, 3), middle.neighbor(E)
    assert_equal cell(3, 2), middle.neighbor(S)
    assert_equal cell(2, 1), middle.neighbor(W)
    assert_nil cell(0, 0).neighbor(N)
    assert_nil cell(0, 0).neighbor(W)
    assert_nil cell(4, 4).neighbor(S)
    assert_nil cell(4, 4).neighbor(E)
    assert_equal '(2,2)', middle.to_s
    assert_nil TheseusCell.from_index(-1)
    assert_nil TheseusCell.from_index(25)
    assert_raises(ArgumentError) { TheseusCell.new(5, 0) }
    assert_raises(ArgumentError) { TheseusCell.new(0, -1) }
  end

  # ---- maze representation ----

  def test_open_maze_has_only_boundary_walls
    maze = TheseusMaze.open
    assert_equal TheseusMaze::BOUNDARY_H, maze.horizontal_mask
    assert_equal TheseusMaze::BOUNDARY_V, maze.vertical_mask
    kept = wall_cells(maze)
    25.times do |index|
      current = TheseusCell.from_index(index)
      assert maze.wall?(current, N) if current.row == 0
      assert maze.wall?(current, S) if current.row == 4
      assert maze.wall?(current, W) if current.col == 0
      assert maze.wall?(current, E) if current.col == 4
      assert !maze.wall?(current, N) if current.row > 0
      assert !maze.wall?(current, S) if current.row < 4
      assert !maze.wall?(current, W) if current.col > 0
      assert !maze.wall?(current, E) if current.col < 4
    end
    assert_equal 20, kept.size
  end

  def test_boundary_walls_cannot_be_removed
    maze = TheseusMaze.open
    maze.set_wall(cell(0, 0), N, false)
    maze.set_wall(cell(0, 0), W, false)
    assert maze.wall?(cell(0, 0), N)
    assert maze.wall?(cell(0, 0), W)
    maze.toggle_wall(cell(4, 4), S)
    assert maze.wall?(cell(4, 4), S)
  end

  def test_interior_wall_is_shared_and_toggles
    maze = TheseusMaze.open
    maze.set_wall(cell(0, 0), E, true)
    assert maze.wall?(cell(0, 0), E)
    assert maze.wall?(cell(0, 1), W)
    maze.set_wall(cell(2, 3), S, true)
    assert maze.wall?(cell(2, 3), S)
    assert maze.wall?(cell(3, 3), N)
    maze.toggle_wall(cell(3, 3), N)
    refute maze.wall?(cell(2, 3), S)
    refute maze.wall?(cell(3, 3), N)
  end

  def test_from_masks_forces_boundaries_and_masks_high_bits
    maze = TheseusMaze.from_masks(1 << 7, 1 << 8)
    assert maze.wall?(cell(0, 2), S)
    assert maze.wall?(cell(1, 2), N)
    assert maze.wall?(cell(1, 1), E)
    assert maze.wall?(cell(1, 2), W)
    assert maze.wall?(cell(0, 0), N)
    assert_equal TheseusMaze::BOUNDARY_H, maze.horizontal_mask & TheseusMaze::BOUNDARY_H
  end

  def test_ascii_parser_reads_known_maze_and_rejects_bad_input
    maze = TheseusMaze.from_ascii(VIDEO1)
    assert maze.wall?(cell(0, 1), S)
    refute maze.wall?(cell(0, 0), S)
    assert maze.wall?(cell(2, 2), W)
    assert maze.wall?(cell(4, 4), S)

    error = assert_raises(TheseusMazeParseError) { TheseusMaze.from_ascii("+--+\n") }
    assert_equal :wrong_line_count, error.kind
    assert_equal 1, error.found

    bad_h = VIDEO1.sub('+  +--+', '+  +- +')
    error = assert_raises(TheseusMazeParseError) { TheseusMaze.from_ascii(bad_h) }
    assert_equal :bad_horizontal_segment, error.kind
    assert_equal 2, error.line
    assert_equal 1, error.cell

    bad_v = VIDEO1.sub('|     |     |  |', '|     *     |  |')
    error = assert_raises(TheseusMazeParseError) { TheseusMaze.from_ascii(bad_v) }
    assert_equal :bad_vertical_segment, error.kind
    assert_equal 3, error.line
    assert_equal 2, error.cell
  end

  def test_ascii_parser_accepts_trailing_spaces_and_blank_lines
    padded = VIDEO1.lines.map { |line| "#{line.chomp}  " }.join("\n")
    maze = TheseusMaze.from_ascii("\n#{padded}\n\n")
    assert_equal TheseusMaze.from_ascii(VIDEO1).horizontal_mask, maze.horizontal_mask
    assert_equal TheseusMaze.from_ascii(VIDEO1).vertical_mask, maze.vertical_mask
  end

  # ---- machine state and action surface ----

  def test_new_machine_initial_fields
    machine = open_machine
    assert_equal cell(0, 0), machine.position
    assert_equal E, machine.heading
    assert_equal cell(4, 4), machine.goal
    assert_equal R::EXPLORE, machine.mode
    assert_equal R::RUNNING, machine.status
    assert_equal R::CLOCKWISE, machine.turn_direction
    assert_nil machine.entry
    refute machine.entry_lock
    refute machine.just_entered
    assert_equal 0, machine.goal_moves
    assert_equal 0, machine.run_moves
    assert_equal Array.new(25, E), machine.memory
    assert machine.open?(E)
    refute machine.open?(N)
  end

  def test_bump_rotates_memory_without_moving
    machine = open_machine
    result = machine.apply(N)
    assert result.valid
    refute result.moved
    assert result.bumped
    refute result.reached_goal
    assert result.advanced
    assert_equal cell(0, 0), result.from
    assert_equal cell(0, 0), result.to
    assert_equal N, result.direction
    assert_equal cell(0, 0), machine.position
    assert_equal N, machine.heading
    assert_equal E, machine.memory_at(cell(0, 0))
    assert_equal 0, machine.run_moves
  end

  def test_turn_direction_changes_bump_and_autopilot_turns
    clockwise = TheseusMachine.with_turn(TheseusMaze.open, cell(0, 0), cell(4, 4), R::CLOCKWISE)
    assert clockwise.apply(N).bumped
    assert_equal E, clockwise.memory_at(cell(0, 0))

    counter = TheseusMachine.with_turn(TheseusMaze.open, cell(0, 0), cell(4, 4), R::COUNTER_CLOCKWISE)
    assert counter.apply(N).bumped
    assert_equal W, counter.memory_at(cell(0, 0))
    turning = TheseusMachine.with_turn(TheseusMaze.open, cell(2, 2), cell(0, 0), R::COUNTER_CLOCKWISE)
    assert turning.autopilot_step.moved
    second = turning.autopilot_step
    assert second.moved
    assert_equal N, second.direction
    assert_equal cell(1, 3), turning.position
  end

  def test_successful_move_records_exit_and_entry
    machine = open_machine
    result = machine.apply(E)
    assert result.valid
    assert result.moved
    refute result.bumped
    refute result.reached_goal
    assert result.advanced
    assert_equal cell(0, 0), result.from
    assert_equal cell(0, 1), result.to
    assert_equal E, result.direction
    assert_equal cell(0, 1), machine.position
    assert_equal E, machine.heading
    assert_equal E, machine.memory_at(cell(0, 0))
    assert_equal 1, machine.run_moves
    assert_equal 0, machine.goal_moves
    assert_equal W, machine.entry
    assert machine.entry_lock
    assert machine.just_entered
  end

  def test_reaching_goal_solves_and_rejects_further_actions
    machine = TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(0, 1))
    result = machine.apply(E)
    assert result.reached_goal
    assert_equal R::SOLVED, machine.status
    assert_equal R::SOLVED, result.status
    before = snapshot(machine)

    rejected = machine.apply(S)
    refute rejected.valid
    refute rejected.moved
    refute rejected.bumped
    refute rejected.reached_goal
    refute rejected.timed_out
    assert_equal cell(0, 1), rejected.from
    assert_equal cell(0, 1), rejected.to
    assert_equal S, rejected.direction
    assert_equal R::SOLVED, rejected.status
    assert_equal before, snapshot(machine)
    assert_nil machine.autopilot_step
  end

  def test_manual_placement_preserves_memory_and_sets_heading
    machine = open_machine
    machine.set_memory(cell(2, 2), W)
    machine.apply(E)
    machine.goal = cell(3, 3)
    machine.place_mouse(cell(2, 2))
    assert_equal cell(2, 2), machine.position
    assert_equal W, machine.heading
    assert_equal W, machine.memory_at(cell(2, 2))
    assert_equal R::RUNNING, machine.status
    assert_equal 0, machine.run_moves
    assert_equal 0, machine.goal_moves
    assert_nil machine.entry
    refute machine.entry_lock
    refute machine.just_entered
  end

  def test_memory_and_reset_controls
    machine = open_machine
    machine.apply(E)
    learned = machine.memory.dup
    machine.start_goal_run(cell(0, 0))
    assert_equal learned, machine.memory
    assert_equal R::GOAL, machine.mode
    assert_equal E, machine.heading
    assert_equal 0, machine.run_moves
    assert_equal R::RUNNING, machine.status

    machine.set_memory(cell(4, 4), S)
    machine.reset_memory(W)
    assert_equal Array.new(25, W), machine.memory
    machine.start_explore(cell(3, 1))
    assert_equal cell(3, 1), machine.position
    assert_equal R::EXPLORE, machine.mode
    assert_equal Array.new(25, W), machine.memory
  end

  def test_walls_and_goal_edits_preserve_memory
    machine = open_machine
    machine.apply(E)
    learned = machine.memory.dup
    machine.set_wall(cell(0, 1), S, true)
    machine.toggle_wall(cell(1, 1), W)
    machine.goal = cell(4, 0)
    assert_equal learned, machine.memory
    assert machine.maze.wall?(cell(0, 1), S)
    assert machine.maze.wall?(cell(1, 1), W)
    assert_equal cell(4, 0), machine.goal
  end

  def test_set_goal_after_solved_marks_run_running
    machine = TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(0, 1))
    machine.apply(E)
    assert_equal R::SOLVED, machine.status
    machine.goal = cell(4, 4)
    assert_equal R::RUNNING, machine.status
    assert_equal cell(4, 4), machine.goal
  end

  def test_action_and_open_masks
    machine = open_machine
    assert_equal [1.0, 1.0, 1.0, 1.0], machine.action_mask
    assert_equal [0.0, 1.0, 1.0, 0.0], machine.open_mask

    solved = TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(0, 1))
    solved.apply(E)
    assert_equal [0.0, 0.0, 0.0, 0.0], solved.action_mask
    assert_equal [0.0, 0.0, 0.0, 0.0], solved.open_mask
  end

  # ---- autopilot, goal runs and limits ----

  def test_first_explore_move_uses_stored_direction
    machine = open_machine
    result = machine.autopilot_step
    assert result.valid
    assert result.moved
    refute result.bumped
    assert_equal cell(0, 0), result.from
    assert_equal cell(0, 1), result.to
    assert_equal E, result.direction
    assert_equal cell(0, 1), machine.position
    assert_equal E, machine.memory_at(cell(0, 0))
  end

  def test_explore_turns_after_entry_and_skips_entry_direction_once
    machine = open_machine
    assert machine.autopilot_step.moved
    # Entered (0,1) heading East with entry West; memory there is East.
    second = machine.autopilot_step
    assert second.moved
    assert_equal S, second.direction
    assert_equal cell(1, 1), machine.position
    # Entered (1,1) from the North; memory East, explore turns to South.
    third = machine.autopilot_step
    assert third.moved
    assert_equal S, third.direction
  end

  def test_video1_explore_then_goal_retrace_matches_reference
    machine = TheseusMachine.new(TheseusMaze.from_ascii(VIDEO1), cell(0, 0), cell(4, 4))
    explore = machine.run_autopilot_summary(100_000)
    assert_equal [70, 30, 40, 0], [explore.steps, explore.moves, explore.bumps, explore.timeouts]
    assert_equal 'SWWWEESENESWSNESESWEEEEEE', machine.memory.map { |d| R.direction_name(d) }.join
    assert_equal R::SOLVED, machine.status
    assert_equal 30, machine.run_moves
    learned = machine.memory.dup

    machine.start_goal_run(cell(0, 0))
    assert_equal learned, machine.memory
    goal = machine.run_autopilot_summary(1_000)
    assert_equal [10, 10, 0, 0], [goal.steps, goal.moves, goal.bumps, goal.timeouts]
    assert goal.steps < explore.steps
    assert_equal R::SOLVED, machine.status
    assert_equal 10, machine.goal_moves
  end

  def test_goal_mode_times_out_and_returns_to_explore_without_clearing_memory
    machine = TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(4, 4))
    machine.set_memory(cell(0, 0), E)
    machine.set_memory(cell(0, 1), S)
    machine.set_memory(cell(1, 1), W)
    machine.set_memory(cell(1, 0), N)
    machine.start_goal_run(cell(0, 0))
    timed_out = nil
    steps = 0
    while steps < 64 && timed_out.nil?
      result = machine.autopilot_step
      steps += 1
      timed_out = result if result.timed_out
    end
    refute_nil timed_out
    assert timed_out.valid
    refute timed_out.moved
    refute timed_out.bumped
    assert_equal R::EXPLORE, timed_out.mode
    assert_equal R::RUNNING, timed_out.status
    assert_equal R::EXPLORE, machine.mode
    assert_equal R::RUNNING, machine.status
    assert_equal 0, machine.goal_moves
    refute machine.just_entered
    assert_equal 26, steps
    assert_equal N, machine.memory_at(cell(1, 0))
  end

  def test_autopilot_summary_counts_and_step_limit
    solve_steps = open_machine.run_autopilot(100_000)
    assert_equal 104, solve_steps

    short = open_machine
    assert_nil short.run_autopilot_summary(103)
    assert_equal R::RUNNING, short.status

    exact = open_machine
    assert_nil exact.run_autopilot_summary(104)
    assert_equal R::SOLVED, exact.status

    summary = TheseusRunSummary.new
    machine = TheseusMachine.new(TheseusMaze.from_ascii(VIDEO1), cell(0, 0), cell(4, 4))
    run = machine.run_autopilot_summary(100_000)
    assert_equal 70, run.steps
    assert_equal run.steps, run.moves + run.bumps + run.timeouts
    again = machine.run_autopilot_summary(10)
    assert_equal [0, 0, 0, 0], [again.steps, again.moves, again.bumps, again.timeouts]
    summary.record(TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(0, 2)).apply(E))
    assert_equal [1, 1, 0, 0], [summary.steps, summary.moves, summary.bumps, summary.timeouts]
  end

  def test_run_policy_uses_direction_actions
    policy = Class.new do
      def next_action(machine)
        machine.open?(TheseusRules::EAST) ? TheseusRules::EAST : TheseusRules::SOUTH
      end
    end.new
    machine = TheseusMachine.new(TheseusMaze.open, cell(0, 0), cell(4, 4))
    summary = machine.run_policy(10_000, policy)
    refute_nil summary
    assert_equal R::SOLVED, machine.status
    assert_equal cell(4, 4), machine.position
    assert_equal summary.steps, summary.moves
  end

  # ---- app wiring ----
end

class TheseusAppTest < Minitest::Test
  include TheseusTestSupport

  def click_mode(app, mode)
    rect = app.mode_button_rect(mode)
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
  end

  def test_app_starts_on_default_maze_with_independent_instances
    first = new_app
    second = new_app
    assert_equal 'Theseus', first.title
    assert_equal TheseusMachine, first.machine.class
    assert first.machine.maze.wall?(cell(1, 0), S)
    assert second.machine.maze.wall?(cell(1, 0), S)
    first.machine.toggle_wall(cell(1, 0), S)
    refute first.machine.maze.wall?(cell(1, 0), S)
    assert second.machine.maze.wall?(cell(1, 0), S)
    first.key(key('space'))
    assert_equal 1, first.instance_variable_get(:@steps)
    assert_equal 1, first.machine.run_moves
    assert_equal 0, second.machine.run_moves
    assert_equal 0, second.instance_variable_get(:@steps)
  end

  def test_keyboard_actions_step_run_pause_reset_and_trace
    app = new_app
    app.key(key('space'))
    assert_equal 1, app.machine.run_moves
    app.key(key('s'))
    refute app.running
    app.key(key('p'))
    assert app.running
    Port.ticks += 12
    app.tick
    assert app.running
    assert_equal 3, app.instance_variable_get(:@steps)
    assert_equal 1, app.machine.run_moves
    app.key(key('p'))
    refute app.running

    app.key(key('t'))
    assert app.retracing
    assert app.running
    assert_equal R::GOAL, app.machine.mode
    assert_equal 0, app.instance_variable_get(:@steps)
    app.key(key('r'))
    refute app.running
    refute app.retracing
    assert_equal Array.new(25, E), app.machine.memory
    assert_equal cell(0, 0), app.machine.position
  end

  def test_full_explore_run_and_trace_through_ticks
    app = new_app
    app.key(key('p'))
    ticks = 0
    while app.machine.status == R::RUNNING && ticks < 200
      Port.ticks += 12
      app.tick
      ticks += 1
    end
    assert_equal R::SOLVED, app.machine.status
    refute app.running
    assert app.solved
    assert_match(/Solved in 50 steps/, app.instance_variable_get(:@message))
    assert_equal 50, app.instance_variable_get(:@steps)

    app.key(key('t'))
    assert app.retracing
    assert app.running
    assert_equal R::GOAL, app.machine.mode
    ticks = 0
    while app.machine.status == R::RUNNING && ticks < 50
      Port.ticks += 12
      app.tick
      ticks += 1
    end
    assert_equal R::SOLVED, app.machine.status
    refute app.running
    assert app.retracing == false
    assert_match(/Retraced the learned route in 8 steps/, app.instance_variable_get(:@message))
    assert_equal 8, app.instance_variable_get(:@steps)
  end

  def test_keyboard_cursor_and_wall_toggle
    app = new_app
    assert_equal Theseus::WALL_MODE, app.edit_mode
    app.key(key('right'))
    assert_equal 1, app.cursor
    app.key(key('down'))
    assert_equal 6, app.cursor
    app.key(key('down', 'down', shift: true))
    assert app.machine.maze.wall?(cell(1, 1), S)
    assert app.machine.maze.wall?(cell(2, 1), N)
    app.key(key('down', 'down', shift: true))
    refute app.machine.maze.wall?(cell(1, 1), S)
  end

  def test_keyboard_start_goal_modes_and_tab_cycle
    app = new_app
    app.key(key('2', '2'))
    assert_equal Theseus::START_MODE, app.edit_mode
    app.key(key('right'))
    app.key(key('down'))
    app.key(key('enter'))
    assert_equal cell(1, 1), app.start_cell
    assert_equal cell(1, 1), app.machine.position
    app.key(key('3', '3'))
    assert_equal Theseus::GOAL_MODE, app.edit_mode
    app.key(key('left'))
    app.key(key('enter'))
    assert_equal cell(4, 3), app.goal_cell
    assert_equal cell(4, 3), app.machine.goal
    app.key(key('tab', "\t"))
    assert_equal Theseus::WALL_MODE, app.edit_mode
    app.key(key('tab', "\t", shift: true))
    assert_equal Theseus::GOAL_MODE, app.edit_mode
  end

  def test_mouse_edits_start_and_goal_cells
    app = new_app
    click_mode(app, Theseus::START_MODE)
    assert_equal Theseus::START_MODE, app.edit_mode
    center = app.cell_center(cell(2, 3).index)
    app.mouse(MouseStub.new('move', center[0], center[1]))
    assert_equal cell(2, 3).index, app.hot_cell
    app.mouse(MouseStub.new('down', center[0], center[1]))
    assert_equal cell(2, 3), app.start_cell

    click_mode(app, Theseus::GOAL_MODE)
    center = app.cell_center(cell(4, 1).index)
    app.mouse(MouseStub.new('down', center[0], center[1]))
    assert_equal cell(4, 1), app.goal_cell
  end

  def test_mouse_edits_wall_and_hover_clears
    app = new_app
    wall_x = app.grid_left + app.cell_size # vertical wall between (0,0) and (0,1)
    wall_y = app.grid_top + (app.cell_size / 2)
    app.mouse(MouseStub.new('move', wall_x, wall_y))
    assert_equal [cell(0, 0).index, E], app.hot_wall
    app.mouse(MouseStub.new('down', wall_x, wall_y))
    assert app.machine.maze.wall?(cell(0, 0), E)
    app.mouse(MouseStub.new('up', wall_x, wall_y))
    app.mouse(MouseStub.new('move', -1, -1))
    assert_nil app.hot_wall
    assert_equal(-1, app.hot_cell)
  end

  def test_mouse_action_buttons_and_reset
    app = new_app
    rect = app.action_button_rect(0)
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2))
    assert_equal 0, app.hot_action
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
    assert_equal 1, app.machine.run_moves
    app.mouse(MouseStub.new('leave', 0, 0))
    assert_equal(-1, app.hot_action)
    reset_rect = app.action_button_rect(3)
    app.mouse(MouseStub.new('down', reset_rect[0] + 2, reset_rect[1] + 2))
    assert_equal 0, app.machine.run_moves
    assert_equal cell(0, 0), app.machine.position
  end

  def test_geometry_fits_minimum_window
    app = new_app
    app.force_width = 200
    app.force_height = 120
    assert app.compact?
    assert app.board_side >= 25
    assert app.cell_size >= 4
    assert app.mode_button_rect(2)[0] + app.mode_button_rect(2)[2] <= 200
    assert app.action_button_rect(3)[0] + app.action_button_rect(3)[2] <= 200
    assert app.action_button_rect(3)[1] + app.action_button_rect(3)[3] <= 120
  end

  def test_registry_and_readme_wiring
    root = File.expand_path('..', __dir__)
    registry = File.read(File.join(root, 'apps/registry.rb'))
    assert_includes registry, "require_relative 'theseus'"
    assert_includes registry, "'Theseus'"
    assert_includes registry, "when 'Theseus' then Theseus.new"
    readme = File.read(File.join(root, 'README.md'))
    assert_includes readme, '| Lodolite Games |'
  end

  # ---- UI motion and feedback ----

  def test_motion_progress_is_eased_and_finishes
    motion = TheseusMotion.new(10)
    refute motion.active?
    assert_equal 256, motion.progress(0)
    motion.start(2, 7, 100)
    assert motion.active?
    assert_equal [2, 7], [motion.from, motion.to]
    assert_equal 0, motion.progress(100)
    assert_equal 192, motion.progress(105)
    refute motion.done?(109)
    assert_equal 256, motion.progress(110)
    assert motion.done?(110)
    motion.finish
    refute motion.active?
  end

  def test_motion_pause_resume_and_cancel
    motion = TheseusMotion.new(12)
    motion.start(0, 1, 0)
    at_pause = motion.progress(4)
    assert_equal 142, at_pause
    motion.pause(4)
    assert motion.paused?
    assert_equal at_pause, motion.progress(20)
    motion.resume(20)
    refute motion.paused?
    assert_equal 16, motion.start_tick
    assert_equal at_pause, motion.progress(20)
    assert_equal 228, motion.progress(24)
    assert motion.done?(28)

    motion.start(1, 2, 40)
    motion.cancel
    refute motion.active?
    assert_equal 256, motion.progress(40)
  end

  def test_step_tweens_mouse_and_reset_mode_trace_cancel_motion
    saved_ticks = Port.ticks
    Port.ticks = 100
    app = new_app
    motion = app.instance_variable_get(:@motion)
    app.key(key('space'))
    assert motion.active?
    assert_equal [0, 1], [motion.from, motion.to]
    assert_equal 100, motion.start_tick
    app.key(key('r'))
    refute motion.active?

    app.key(key('space'))
    assert motion.active?
    app.key(key('t'))
    refute motion.active?
    assert app.retracing

    app.key(key('space'))
    assert motion.active?
    app.key(key('2', '2'))
    refute motion.active?
  ensure
    Port.ticks = saved_ticks
  end

  def test_reaching_goal_keeps_final_tween_and_pulses_briefly
    saved_ticks = Port.ticks
    Port.ticks = 200
    app = new_app
    app.goal_cell = cell(0, 1)
    app.key(key('space'))
    assert app.solved
    motion = app.instance_variable_get(:@motion)
    assert motion.active?
    assert_equal [0, 1], [motion.from, motion.to]
    assert_equal 200, app.instance_variable_get(:@solved_tick)
    assert_equal 230, app.solved_pulse_strength(200)
    assert app.solve_pulse_animating?(200)
    refute app.solve_pulse_animating?(200 + TheseusUi::SOLVE_PULSE_TICKS)
    assert_equal 160, app.solved_pulse_strength(200 + TheseusUi::SOLVE_PULSE_TICKS)
  ensure
    Port.ticks = saved_ticks
  end

  def test_drag_updates_hot_wall_preview
    app = new_app
    first_x = app.grid_left + app.cell_size
    first_y = app.grid_top + (app.cell_size / 2)
    second_x = app.grid_left + (app.cell_size * 2)
    second_y = app.grid_top + (app.cell_size / 2)
    app.mouse(MouseStub.new('down', first_x, first_y))
    app.mouse(MouseStub.new('drag', second_x, second_y))
    assert_equal [cell(0, 1).index, E], app.hot_wall
  end
end

class TheseusAboutTest < Minitest::Test
  include TheseusTestSupport

  # ---- About overlay ----

  def open_about(app)
    app.key(key('a'))
    assert app.about_open?
  end

  def texts(canvas)
    canvas.calls.filter_map do |name, args|
      case name
      when :text then args[2]
      when :text_center then args[4]
      end
    end
  end

  def test_about_button_opens_and_shortcut_a_toggles_it
    app = new_app
    refute app.about_open?
    rect = app.about_button_rect
    assert_operator rect[0] + rect[2], :<=, app.width
    assert_operator rect[0], :>=, 0
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2))
    assert app.hot_about
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
    assert app.about_open?
    refute app.running
    app.key(key('a'))
    refute app.about_open?
    app.key(key('a'))
    assert app.about_open?
    app.key(key('esc'))
    refute app.about_open?
  end

  def test_about_button_again_escape_and_clicking_outside_close_it
    app = new_app
    open_about(app)
    canvas = FakeCanvas.new
    app.draw(canvas)
    rect = app.about_button_rect
    assert(canvas.calls.any? { |name, args| name == :button && args[4] == 'About' && args[6] == true })
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
    refute app.about_open?

    open_about(app)
    app.key(key('escape'))
    refute app.about_open?

    open_about(app)
    app.mouse(MouseStub.new('down', 4, 4))
    refute app.about_open?
  end

  def test_about_overlay_shows_history_images_credits_and_links
    app = new_app
    open_about(app)
    canvas = FakeCanvas.new
    app.draw(canvas)
    joined = texts(canvas).join("\n")
    flat = texts(canvas).join(' ')
    ['About Theseus', 'Bell Labs', '1950', 'Claude Shannon', 'Mighty Mouse', '5×5',
     'brass wheels', '75 telephone relays', '2-bit', '24 moves', '1951 Macy Conference',
     '1952 Bell Labs', 'Popular Science', 'reconstruction from ldlt-theseus'].each do |part|
      assert_includes flat, part
    end
    assert_includes flat, 'Claude Shannon with the open case of Theseus, 1952 — via theseus.livive.net'
    assert_includes flat, 'The wheeled magnetic mouse with copper whiskers — via theseus.livive.net'
    assert_includes joined, 'Explore more…'
    assert_includes joined, 'Source on GitHub'
    assert_includes joined, TheseusAboutPanel::LINK_URLS[0]
    assert_includes joined, TheseusAboutPanel::LINK_URLS[1]
    assert_equal 2, canvas.draw_calls.size
    assert_equal %i[draw draw], canvas.draw_calls.map(&:first)
    image_calls = canvas.draw_calls
    assert_same TheseusAboutImages.shannon, image_calls[0][1][0]
    assert_same TheseusAboutImages.mouse, image_calls[1][1][0]
  end

  def test_about_overlay_intercepts_game_keys_and_mouse
    app = new_app
    app.key(key('2', '2'))
    assert_equal Theseus::START_MODE, app.edit_mode
    app.key(key('a'))
    assert app.about_open?
    start_x, start_y = app.cell_center(cell(2, 2).index)
    wall_x = app.grid_left + app.cell_size
    wall_y = app.grid_top + (app.cell_size / 2)
    walls = [app.machine.maze.horizontal_mask, app.machine.maze.vertical_mask]
    app.key(key('space'))
    app.key(key('p'))
    app.key(key('r'))
    app.key(key('right'))
    app.key(key('down', 'down', shift: true))
    app.mouse(MouseStub.new('down', wall_x, wall_y))
    app.mouse(MouseStub.new('down', start_x, start_y))
    assert app.about_open?
    assert_equal Theseus::START_MODE, app.edit_mode
    assert_equal 0, app.instance_variable_get(:@steps)
    assert_equal 0, app.machine.run_moves
    assert_equal cell(0, 0), app.start_cell
    assert_equal 0, app.cursor
    assert_equal walls, [app.machine.maze.horizontal_mask, app.machine.maze.vertical_mask]
    refute app.running
  end

  def test_about_overlay_pauses_running_and_resumes_on_close
    saved_ticks = Port.ticks
    Port.ticks = 100
    app = new_app
    app.key(key('p'))
    assert app.running
    app.key(key('a'))
    assert app.about_open?
    refute app.running
    steps = app.instance_variable_get(:@steps)
    Port.ticks += 50
    app.tick
    assert_equal steps, app.instance_variable_get(:@steps)
    app.key(key('a'))
    refute app.about_open?
    assert app.running
    Port.ticks += 12
    app.tick
    assert_operator app.instance_variable_get(:@steps), :>, steps
  ensure
    Port.ticks = saved_ticks
  end

  def test_about_scrolls_with_keys_wheel_and_clamps
    app = new_app
    open_about(app)
    canvas = FakeCanvas.new
    app.draw(canvas)
    about = app.about
    assert_operator about.max_scroll, :>, 0
    assert_equal 0, about.scroll

    app.key(key('down'))
    assert_operator about.scroll, :>, 0
    app.key(key('pgdn'))
    page = about.scroll
    assert_operator page, :>, 0
    app.key(key('end'))
    assert_equal about.max_scroll, about.scroll
    app.key(key('down'))
    assert_equal about.max_scroll, about.scroll
    app.key(key('home'))
    assert_equal 0, about.scroll
    app.key(key('up'))
    assert_equal 0, about.scroll
    app.key(key('pgup'))
    assert_equal 0, about.scroll

    app.mouse(WheelStub.new('wheel', 100, 100, 1))
    assert_operator about.scroll, :>, 0
    first = about.scroll
    app.mouse(WheelStub.new('wheel', 100, 100, -1))
    assert_operator about.scroll, :<, first
    app.mouse(WheelStub.new('wheel', 100, 100, -5))
    assert_equal 0, about.scroll
    app.mouse(WheelStub.new('wheel', 100, 100, 50))
    assert_equal about.max_scroll, about.scroll
  end

  def test_about_compact_200x120_fits_and_scrolls_without_overflow
    app = compact_about_app
    px, py, pw, ph = app.about.panel_rect
    assert_compact_panel_bounds(px, py, pw, ph)
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert_operator app.about.max_scroll, :>, 0
    assert_equal %i[scale scale], canvas.draw_calls.map(&:first)
    assert_text_inside_window(canvas)
    assert_compact_scroll_moves_content(app, canvas, px, pw)
  end

  def compact_about_app
    app = new_app
    app.force_width = 200
    app.force_height = 120
    open_about(app)
    app
  end

  def assert_compact_panel_bounds(x, y, w, h)
    assert_operator x, :>=, 0
    assert_operator y, :>=, 0
    assert_operator x + w, :<=, 200
    assert_operator y + h, :<=, 120
  end

  def assert_text_inside_window(canvas)
    texts(canvas).each do |line|
      assert_operator canvas.text_w(line, Gfx::SMALL), :<=, 200, "text too wide: #{line}"
    end
    canvas.calls.each do |name, args|
      next unless name == :text

      assert_operator args[0], :>=, 0, "text left of window: #{args.inspect}"
      assert_operator args[0] + canvas.text_w(args[2], Gfx::SMALL), :<=, 200, "text overflows: #{args.inspect}"
      assert_operator args[1], :>=, 0
    end
  end

  def text_y(canvas, wanted)
    canvas.calls.find { |name, args| name == :text && args[2] == wanted }[1][1]
  end

  def assert_compact_scroll_moves_content(app, canvas, panel_x, panel_w)
    first_y = text_y(canvas, 'Bell Labs · 1950')
    app.key(key('down'))
    scrolled = FakeCanvas.new
    app.draw(scrolled)
    assert_operator text_y(scrolled, 'Bell Labs · 1950'), :<, first_y
    rect = app.about.link_rects[0]
    assert_operator rect[0], :>=, panel_x
    assert_operator rect[0] + rect[2], :<=, panel_x + panel_w
    assert_operator rect[2], :>, 20
  end

  def test_about_links_click_focus_hover_and_status
    app = open_about_drawn
    canvas = @about_canvas
    about = app.about
    rect0 = about.link_rects[0]
    rect1 = about.link_rects[1]
    assert_equal 0, about.focus
    assert_focus_ring(canvas, rect0[0] - 2, rect0[1] - 2)
    app.mouse(MouseStub.new('move', rect1[0] + 5, rect1[1] + 5))
    assert_equal 1, about.hot
    hover_canvas = FakeCanvas.new
    app.draw(hover_canvas)
    assert_hover_border(hover_canvas, rect1)
    app.mouse(MouseStub.new('move', -1, -1))
    assert_equal(-1, about.hot)
    app.mouse(MouseStub.new('down', rect0[0] + 5, rect0[1] + 5))
    assert_equal TheseusAboutPanel::LINK_URLS[0], Clipboard.text
    assert_includes about.status, 'Link copied:'
    assert_includes about.status, 'https://theseus.livive.net/'
    status_canvas = FakeCanvas.new
    app.draw(status_canvas)
    assert_includes texts(status_canvas).join("\n"), 'Link copied:'
  end

  def open_about_drawn
    app = new_app
    open_about(app)
    @about_canvas = FakeCanvas.new
    app.draw(@about_canvas)
    app
  end

  def assert_focus_ring(canvas, x, y)
    assert(canvas.calls.any? do |name, args|
      name == :rrect_line && args[0] == x && args[1] == y && args[5] == Theme::BLUE
    end)
  end

  def assert_hover_border(canvas, rect)
    color = Gfx.mix(Theme::BORDER, Theme::TEXT, 0.35)
    assert(canvas.calls.any? do |name, args|
      name == :rrect_line && args[0] == rect[0] && args[1] == rect[1] && args[5] == color
    end)
  end

  def test_about_links_keyboard_tab_arrows_enter_space_and_digits
    app = open_about_drawn
    about = app.about
    app.key(key('tab'))
    assert_equal 1, about.focus
    app.key(key('enter'))
    assert_equal TheseusAboutPanel::LINK_URLS[1], Clipboard.text
    assert_includes about.status, 'https://github.com/jpeckenpaugh/theseus-livive-net'
    app.key(key('left'))
    assert_equal 0, about.focus
    app.key(key('space'))
    assert_equal TheseusAboutPanel::LINK_URLS[0], Clipboard.text
    Clipboard.text = +''
    app.key(key('2', '2'))
    assert_equal TheseusAboutPanel::LINK_URLS[1], Clipboard.text
    Clipboard.text = +''
    app.key(key('1', '1'))
    assert_equal TheseusAboutPanel::LINK_URLS[0], Clipboard.text
    assert app.about_open?
  end

  def test_about_image_data_decodes_lazily_to_canvas_pixels_and_caches
    saved_shannon = TheseusAboutImages.instance_variable_get(:@shannon)
    saved_mouse = TheseusAboutImages.instance_variable_get(:@mouse)
    TheseusAboutImages.instance_variable_set(:@shannon, nil)
    TheseusAboutImages.instance_variable_set(:@mouse, nil)
    shannon = TheseusAboutImages.shannon
    assert_same shannon, TheseusAboutImages.shannon
    assert_instance_of Canvas, shannon
    assert_equal [160, 202], [shannon.w, shannon.h]
    assert_equal 160 * 202, shannon.px.size
    assert(shannon.px.all? { |pixel| (pixel >> 24) == 255 })
    assert_operator shannon.px.uniq.size, :<=, 16
    assert_operator shannon.px.uniq.size, :>, 1
    mouse = TheseusAboutImages.mouse
    assert_same mouse, TheseusAboutImages.mouse
    assert_equal [160, 202], [mouse.w, mouse.h]
    refute_equal shannon.px.first, mouse.px.first
    assert_equal 0, TheseusAboutImages.six('A'.ord)
    assert_equal 26, TheseusAboutImages.six('a'.ord)
    assert_equal 52, TheseusAboutImages.six('0'.ord)
    assert_equal 62, TheseusAboutImages.six('+'.ord)
    assert_equal 63, TheseusAboutImages.six('/'.ord)
  ensure
    TheseusAboutImages.instance_variable_set(:@shannon, saved_shannon)
    TheseusAboutImages.instance_variable_set(:@mouse, saved_mouse)
  end

  def test_app_opens_single_player_title_screen
    app = Theseus.new
    assert app.start_open?
    assert_equal 1, app.instance_variable_get(:@start).button_count
    canvas = FakeCanvas.new
    app.draw(canvas)
    joined = canvas.texts.join("\n")
    assert_includes joined, 'Start'
    refute_includes joined, '2 Player'
    app.key(key('2', '2'))
    assert app.start_open?
    app.key(key('space'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    assert_equal 0, app.instance_variable_get(:@steps)
    app.key(key('space'))
    assert_equal 1, app.instance_variable_get(:@steps)
  end
end

class TheseusOptionsTest < Minitest::Test
  include TheseusTestSupport

  def generated_maze_solution_path(app)
    distances = TheseusMazes.distances_from(app.machine.maze, app.start_cell.index)
    distances[app.goal_cell.index]
  end

  def test_historical_layout_presets_parse_and_include_all_five_reference_names
    assert_equal ['Default', 'Getty', 'Trace', 'Film I', 'Film II', 'Film IIa'],
                 TheseusMazes::LAYOUT_LABELS
    TheseusMazes::LAYOUT_COUNT.times do |index|
      maze = TheseusMazes.maze_for_layout(index)
      distances = TheseusMazes.distances_from(maze, 0)
      assert_equal 25, distances.size
      refute(distances.any? { |distance| distance < 0 })
      assert_operator distances[24], :>, 0
    end
    assert_equal 'Getty', TheseusMazes.layout_label(1)
    assert_equal 'Film I', TheseusMazes.layout_label(3)
  end

  def test_generated_mazes_are_connected_solvable_and_cover_difficulty_bands
    lengths = []
    3.times { lengths << [] }
    12.times do |sample|
      TheseusMazes::DIFFICULTY_COUNT.times do |difficulty|
        result = TheseusMazes.generate(difficulty, 1000 + (sample * 97))
        distances = TheseusMazes.distances_from(result.maze, result.start_cell.index)
        refute(distances.any? { |distance| distance < 0 })
        assert_equal result.path_length, distances[result.goal_cell.index]
        refute_equal result.start_cell, result.goal_cell
        assert_equal TheseusMaze::BOUNDARY_H, result.maze.horizontal_mask & TheseusMaze::BOUNDARY_H
        assert_equal TheseusMaze::BOUNDARY_V, result.maze.vertical_mask & TheseusMaze::BOUNDARY_V
        assert_operator result.path_length, :>=, TheseusMazes::MIN_PATH[difficulty]
        assert_operator result.path_length, :<=, TheseusMazes::MAX_PATH[difficulty]
        lengths[difficulty] << result.path_length
      end
    end
    assert_operator lengths[0].max, :<, lengths[2].min
    assert_operator lengths[1].min, :>, lengths[0].max
  end

  def test_keyboard_shortcuts_cycle_layout_difficulty_and_randomize
    app = new_app
    assert_equal 'Default', app.layout_name
    app.key(key('m', 'm'))
    assert_equal 1, app.layout_index
    assert_equal 'Getty', app.layout_name
    assert_equal TheseusMazes.maze_for_layout(1).horizontal_mask, app.machine.maze.horizontal_mask
    assert_equal cell(0, 0), app.start_cell
    assert_equal cell(4, 4), app.goal_cell
    app.key(key('m', 'm', shift: true))
    assert_equal 'Default', app.layout_name

    app.key(key('d', 'd'))
    assert_equal 1, app.difficulty
    assert_equal 'Medium', app.difficulty_name
    app.key(key('d', 'd', shift: true))
    assert_equal 0, app.difficulty

    app.key(key('g', 'g'))
    assert app.layout_random
    assert_equal 'Random', app.layout_name
    assert_match(/Random maze: Easy \(path \d+\)/, app.instance_variable_get(:@message))
    distance = generated_maze_solution_path(app)
    assert_operator distance, :>=, TheseusMazes::MIN_PATH[0]
    assert_operator distance, :<=, TheseusMazes::MAX_PATH[0]
    assert_equal 0, app.instance_variable_get(:@steps)
  end

  def test_randomize_resets_progress_and_difficulty_changes_future_mazes
    app = new_app
    app.key(key('space'))
    assert_equal 1, app.instance_variable_get(:@steps)
    app.key(key('d', 'd'))
    app.key(key('d', 'd'))
    assert_equal 2, app.difficulty
    app.key(key('g', 'g'))
    assert_equal 0, app.instance_variable_get(:@steps)
    assert_empty app.instance_variable_get(:@trail)
    assert_match(/Random maze: Hard \(path \d+\)/, app.instance_variable_get(:@message))
    distance = generated_maze_solution_path(app)
    assert_operator distance, :>=, TheseusMazes::MIN_PATH[2]
    assert_operator distance, :<=, TheseusMazes::MAX_PATH[2]
  end

  def test_search_behaviors_cycle_and_run_on_the_same_maze
    app = new_app
    maze_h = app.machine.maze.horizontal_mask
    maze_v = app.machine.maze.vertical_mask
    assert_equal TheseusSearch::HISTORICAL, app.behavior

    app.key(key('b', 'b'))
    assert_equal TheseusSearch::HISTORICAL_CCW, app.behavior
    assert_equal TheseusRules::COUNTER_CLOCKWISE, app.machine.turn
    assert_equal maze_h, app.machine.maze.horizontal_mask
    assert_equal maze_v, app.machine.maze.vertical_mask

    app.key(key('b', 'b'))
    assert_equal TheseusSearch::RANDOM_OPEN, app.behavior
    assert_equal TheseusRules::CLOCKWISE, app.machine.turn
    before = app.machine.position.index
    app.key(key('space'))
    assert_equal 1, app.instance_variable_get(:@steps)
    refute_equal before, app.machine.position.index

    app.key(key('b', 'b'))
    assert_equal TheseusSearch::WALL_FOLLOWER, app.behavior
    assert_equal 0, app.instance_variable_get(:@steps)
    app.key(key('space'))
    assert_equal 1, app.instance_variable_get(:@steps)
    assert app.machine.run_moves >= 1

    app.key(key('b', 'b'))
    assert_equal TheseusSearch::HISTORICAL, app.behavior
    assert_equal 'Running Shannon\'s autopilot...', app.running_policy_text
  end

  def test_wall_follower_prefers_left_then_forward_right_and_back
    maze = TheseusMaze.open
    machine = TheseusMachine.new(maze, cell(2, 2), cell(4, 4))
    assert_equal TheseusRules::NORTH, TheseusSearch.next_direction(TheseusSearch::WALL_FOLLOWER, machine, nil)
    machine.apply(TheseusRules::WEST)
    assert_equal TheseusRules::SOUTH, TheseusSearch.next_direction(TheseusSearch::WALL_FOLLOWER, machine, nil)
  end

  def test_option_buttons_click_hover_and_fit_compact_window
    app = new_app
    app.force_width = 200
    app.force_height = 120
    assert app.compact?
    4.times do |index|
      x, y, w, h = app.option_button_rect(index)
      assert_operator w, :>, 0
      assert_operator x, :>=, 0
      assert_operator x + w, :<=, 200
      assert_operator y + h, :<=, 120
    end
    assert_operator app.board_side, :>=, 25
    assert_operator app.cell_size, :>=, 4
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert(canvas.calls.any? { |name, args| name == :button && args[4] == 'Rand' })

    app.force_width = 520
    app.force_height = 560
    rect = app.option_button_rect(2)
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2))
    assert_equal 2, app.hot_option
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
    assert_equal 1, app.difficulty
    app.mouse(MouseStub.new('leave', 0, 0))
    assert_equal(-1, app.hot_option)

    app.mouse(MouseStub.new('down', app.option_button_rect(0)[0] + 2,
                            app.option_button_rect(0)[1] + 2))
    assert app.layout_random
    assert_match(/Random maze: Medium/, app.instance_variable_get(:@message))
  end

  def test_title_screen_gem_grows_and_fades_in
    Port.ticks = 0
    app = Theseus.new
    canvas = FakeCanvas.new
    app.draw(canvas)
    gem_scale = canvas.calls.find { |name, _args| name == :scale }
    refute_nil gem_scale
    assert_equal LodoliteGem.image, gem_scale[1][0]
    assert_operator gem_scale[1][3], :<, 128
    assert(canvas.calls.any? { |name, args| name == :fill && (args[4] >> 24) > 0 })
    intro = app.instance_variable_get(:@start).instance_variable_get(:@gem)
    assert intro.active?
    Port.ticks = 25
    app.tick
    assert intro.active?
    Port.ticks = 50
    app.tick
    refute intro.active?
    final = FakeCanvas.new
    app.draw(final)
    scale = final.calls.find { |name, _args| name == :scale }
    assert_equal [128, 128], scale[1][3, 2]
  end

  def test_about_is_available_on_title_screen_and_pauses_there
    app = Theseus.new
    assert app.start_open?
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert(canvas.calls.any? { |name, args| name == :button && args[4] == 'About' })
    rect = app.about_button_rect
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2))
    assert app.hot_about
    app.mouse(MouseStub.new('down', rect[0] + 2, rect[1] + 2))
    assert app.about_open?
    assert app.start_open?
    overlay = FakeCanvas.new
    app.draw(overlay)
    assert_includes overlay.texts.join("\n"), 'About Theseus'
    app.key(key('esc'))
    refute app.about_open?
    assert app.start_open?
    assert_equal 0, app.instance_variable_get(:@steps)

    app.key(key('a', 'a'))
    assert app.about_open?
    app.key(key('esc'))
    refute app.about_open?
    assert app.start_open?
    app.key(key('enter'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    assert_equal 0, app.instance_variable_get(:@steps)
  end
end
