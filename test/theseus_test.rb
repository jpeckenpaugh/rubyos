# Tests of Theseus (apps/theseus.rb) on Ruby 3.4:
#   ruby test/theseus_test.rb
# The rule tests mirror ldlt-theseus 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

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
  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end
end

require_relative '../apps/theseus'

KeyStub = Struct.new(:name, :char, :shift)
MouseStub = Struct.new(:kind, :x, :y)

module TheseusTestSupport
  R = TheseusRules
  N = R::NORTH
  E = R::EAST
  S = R::SOUTH
  W = R::WEST

  def cell(row, col) = TheseusCell.new(row, col)

  def new_app
    app = Theseus.new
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
