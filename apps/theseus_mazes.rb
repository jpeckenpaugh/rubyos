# Historical maze layouts, a small solvable-maze generator and the search
# policies selectable in the Theseus app. Loaded after the core Theseus rules
# classes; methods here refer to them at call time.

# Small deterministic 32-bit generator for maze randomization and the random
# walker baseline. No clock or process state is used when a seed is given.
class TheseusRng
  def initialize(seed)
    @state = seed.to_i & 0xFFFFFFFF
    @state = 1 if @state == 0
  end

  def next_u32
    @state = ((@state * 1_664_525) + 1_013_904_223) & 0xFFFFFFFF
  end

  def pick(count)
    return 0 if count <= 1

    next_u32 % count
  end

  def shuffle(values)
    index = values.size - 1
    while index > 0
      other = pick(index + 1)
      value = values[index]
      values[index] = values[other]
      values[other] = value
      index -= 1
    end
    values
  end
end

# Result of generating one random maze for a difficulty.
class TheseusGeneratedMaze
  attr_reader :maze, :start_cell, :goal_cell, :path_length, :difficulty

  def initialize(maze, start_cell, goal_cell, path_length, difficulty)
    @maze = maze
    @start_cell = start_cell
    @goal_cell = goal_cell
    @path_length = path_length
    @difficulty = difficulty
  end
end

module TheseusMazes
  include TheseusRules

  DIFFICULTY_LABELS = %w[Easy Medium Hard].freeze
  DIFFICULTY_SHORT = %w[Easy Med Hard].freeze
  DIFFICULTY_COUNT = 3

  # Index 0 is the app's original default layout; the next five are the
  # layouts transcribed from raigl/TheseusSimProcessing / theseus-livive-net.
  LAYOUT_LABELS = ['Default', 'Getty', 'Trace', 'Film I', 'Film II', 'Film IIa'].freeze
  LAYOUT_COUNT = 6
  LAYOUT_SHORT = ['Def', 'Getty', 'Trace', 'Film I', 'Film II', 'Film IIa'].freeze
  HISTORICAL_COUNT = 5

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

  GETTY_MAZE = [
    '+--+--+--+--+--+',
    '|           |  |',
    '+  +  +  +--+  +',
    '|  |  |  |     |',
    '+  +--+  +  +--+',
    '|  |     |     |',
    '+  +--+  +--+  +',
    '|     |     |  |',
    '+  +  +--+--+  +',
    '|  |           |',
    '+--+--+--+--+--+'
  ].join("\n").freeze

  TRACE_MAZE = [
    '+--+--+--+--+--+',
    '|              |',
    '+  +--+  +  +  +',
    '|     |  |  |  |',
    '+  +--+--+  +  +',
    '|  |        |  |',
    '+  +--+--+--+  +',
    '|  |     |  |  |',
    '+  +  +  +  +--+',
    '|     |        |',
    '+--+--+--+--+--+'
  ].join("\n").freeze

  FILM1_MAZE = [
    '+--+--+--+--+--+',
    '|              |',
    '+  +--+--+  +  +',
    '|     |     |  |',
    '+--+  +--+  +  +',
    '|     |  |  |  |',
    '+  +--+  +--+  +',
    '|  |        |  |',
    '+  +--+  +--+--+',
    '|              |',
    '+--+--+--+--+--+'
  ].join("\n").freeze

  FILM2_MAZE = [
    '+--+--+--+--+--+',
    '|              |',
    '+  +--+--+  +--+',
    '|     |     |  |',
    '+--+  +--+  +  +',
    '|     |  |  |  |',
    '+  +  +  +--+  +',
    '|  |           |',
    '+  +--+--+--+--+',
    '|              |',
    '+--+--+--+--+--+'
  ].join("\n").freeze

  FILM2A_MAZE = [
    '+--+--+--+--+--+',
    '|              |',
    '+  +--+--+  +  +',
    '|     |     |  |',
    '+--+  +--+  +  +',
    '|     |  |  |  |',
    '+  +  +  +--+  +',
    '|  |        |  |',
    '+  +--+--+--+  +',
    '|              |',
    '+--+--+--+--+--+'
  ].join("\n").freeze

  MAZES = [DEFAULT_MAZE, GETTY_MAZE, TRACE_MAZE, FILM1_MAZE, FILM2_MAZE, FILM2A_MAZE].freeze

  # Extra walls removed from the spanning tree after carving. More openings
  # make easier mazes with loops and shortcuts; Hard keeps the tree intact.
  EXTRA_OPENINGS = [10, 4, 0].freeze
  MIN_PATH = [2, 7, 13].freeze
  MAX_PATH = [6, 12, 24].freeze
  MAX_ATTEMPTS = 64

  def self.maze_for_layout(index)
    safe = index.clamp(0, LAYOUT_COUNT - 1)
    TheseusMaze.from_ascii(MAZES[safe])
  end

  def self.layout_label(index)
    safe = index.clamp(0, LAYOUT_COUNT - 1)
    LAYOUT_LABELS[safe]
  end

  def self.difficulty_label(index)
    DIFFICULTY_LABELS[index.clamp(0, DIFFICULTY_COUNT - 1)]
  end

  def self.generate(difficulty, seed)
    level = difficulty.clamp(0, DIFFICULTY_COUNT - 1)
    best = nil
    best_score = -1_000_000
    attempt = 0
    while attempt < MAX_ATTEMPTS
      rng = TheseusRng.new(seed + (attempt * 7919))
      result = generate_attempt(level, rng)
      score = distance_score(level, result.path_length)
      return result if score >= 1000

      if score > best_score
        best_score = score
        best = result
      end
      attempt += 1
    end
    best
  end

  def self.distance_score(level, distance)
    min = MIN_PATH[level]
    max = MAX_PATH[level]
    return 1000 + distance if distance.between?(min, max)

    distance < min ? distance - min : max - distance
  end

  def self.generate_attempt(level, rng)
    maze = carve_tree(rng)
    open_extra_walls(maze, EXTRA_OPENINGS[level], rng)
    start_index = rng.pick(N_CELLS)
    distances = distances_from(maze, start_index)
    goal_index = choose_goal(distances, level, rng)
    start_cell = TheseusCell.from_index(start_index)
    goal_cell = TheseusCell.from_index(goal_index)
    TheseusGeneratedMaze.new(maze, start_cell, goal_cell, distances[goal_index], level)
  end

  def self.carve_tree(rng)
    maze = TheseusMaze.from_masks(TheseusMaze::H_MASK, TheseusMaze::V_MASK)
    visited = Array.new(N_CELLS, false)
    start = rng.pick(N_CELLS)
    visited[start] = true
    stack = [start]
    until stack.empty?
      current = stack[-1]
      directions = shuffled_open_neighbors(rng, current, visited)
      if directions.empty?
        stack.pop
      else
        direction = directions[0]
        neighbor = neighbor_index(current, direction)
        maze.set_wall(TheseusCell.from_index(current), direction, false)
        visited[neighbor] = true
        stack << neighbor
      end
    end
    maze
  end

  def self.shuffled_open_neighbors(rng, index, visited)
    row = index / GRID
    col = index % GRID
    directions = []
    directions << NORTH if row > 0 && !visited[index - GRID]
    directions << EAST if col < GRID - 1 && !visited[index + 1]
    directions << SOUTH if row < GRID - 1 && !visited[index + GRID]
    directions << WEST if col > 0 && !visited[index - 1]
    rng.shuffle(directions)
  end

  def self.neighbor_index(index, direction)
    row = index / GRID
    col = index % GRID
    case direction
    when NORTH then ((row - 1) * GRID) + col
    when EAST then (row * GRID) + col + 1
    when SOUTH then ((row + 1) * GRID) + col
    else (row * GRID) + col - 1
    end
  end

  def self.open_extra_walls(maze, count, rng)
    walls = remaining_interior_walls(maze)
    left = count
    while left > 0 && !walls.empty?
      pick_index = rng.pick(walls.size)
      wall = walls[pick_index]
      maze.set_wall(TheseusCell.from_index(wall[0]), wall[1], false)
      walls[pick_index] = walls[-1]
      walls.pop
      left -= 1
    end
  end

  def self.remaining_interior_walls(maze)
    walls = []
    index = 0
    while index < N_CELLS
      cell = TheseusCell.from_index(index)
      walls << [index, EAST] if (index % GRID) < GRID - 1 && maze.wall?(cell, EAST)
      walls << [index, SOUTH] if (index / GRID) < GRID - 1 && maze.wall?(cell, SOUTH)
      index += 1
    end
    walls
  end

  def self.distances_from(maze, start_index)
    distances = Array.new(N_CELLS, -1)
    distances[start_index] = 0
    queue = [start_index]
    head = 0
    while head < queue.size
      current = queue[head]
      head += 1
      cell = TheseusCell.from_index(current)
      index = 0
      while index < DIRECTIONS.size
        direction = DIRECTIONS[index]
        enqueue_neighbor(queue, distances, current, direction) unless maze.wall?(cell, direction)
        index += 1
      end
    end
    distances
  end

  def self.enqueue_neighbor(queue, distances, current, direction)
    neighbor = neighbor_index(current, direction)
    return unless distances[neighbor] < 0

    distances[neighbor] = distances[current] + 1
    queue << neighbor
  end

  def self.choose_goal(distances, level, rng)
    min = MIN_PATH[level]
    max = MAX_PATH[level]
    return farthest_index(distances) if level == 2

    candidates = []
    index = 0
    while index < distances.size
      distance = distances[index]
      candidates << index if distance.between?(min, max)
      index += 1
    end
    return farthest_index(distances) if candidates.empty?

    candidates[rng.pick(candidates.size)]
  end

  def self.farthest_index(distances)
    best = 0
    best_distance = -1
    index = 0
    while index < distances.size
      if distances[index] > best_distance
        best_distance = distances[index]
        best = index
      end
      index += 1
    end
    best
  end
end

# Search behaviors selectable from the Theseus option row.
module TheseusSearch
  HISTORICAL = 0
  HISTORICAL_CCW = 1
  RANDOM_OPEN = 2
  WALL_FOLLOWER = 3
  COUNT = 4
  LABELS = ['Historical CW', 'Historical CCW', 'Random walker', 'Wall follower'].freeze
  SHORT_LABELS = %w[CW CCW Rand Wall].freeze

  def self.label(index)
    LABELS[index.clamp(0, COUNT - 1)]
  end

  def self.short_label(index)
    SHORT_LABELS[index.clamp(0, COUNT - 1)]
  end

  def self.historical?(index)
    [HISTORICAL, HISTORICAL_CCW].include?(index)
  end

  def self.turn_direction(index)
    index == HISTORICAL_CCW ? TheseusRules::COUNTER_CLOCKWISE : TheseusRules::CLOCKWISE
  end

  # Next direction for sensor-only baselines. Returns nil when the historical
  # autopilot should handle the step instead.
  def self.next_direction(index, machine, rng)
    return nil if historical?(index)

    if index == RANDOM_OPEN
      directions = []
      direction = 0
      while direction < 4
        directions << direction if machine.open?(direction)
        direction += 1
      end
      return rng.pick(4) if directions.empty?

      return directions[rng.pick(directions.size)]
    end

    heading = machine.heading
    left = TheseusRules.turn(heading, TheseusRules::COUNTER_CLOCKWISE)
    right = TheseusRules.turn(heading, TheseusRules::CLOCKWISE)
    back = TheseusRules.opposite(heading)
    candidates = [left, heading, right, back]
    candidate_index = 0
    while candidate_index < candidates.size
      direction = candidates[candidate_index]
      return direction if machine.open?(direction)

      candidate_index += 1
    end
    heading
  end
end

# App-facing option state and actions for maze layouts, random generation,
# difficulty and search behavior. Included by Theseus to keep the App class
# focused on wiring and rules.
module TheseusOptions
  def init_theseus_options
    @layout_index = 0
    @layout_random = false
    @difficulty = 0
    @behavior = TheseusSearch::HISTORICAL
    @hot_option = -1
    @maze_seed = 0
    @random_seed = 12_345
    @rng = TheseusRng.new(@random_seed)
  end

  def layout_name
    @layout_random ? 'Random' : TheseusMazes.layout_label(@layout_index)
  end

  def layout_short_name
    @layout_random ? 'Rand' : TheseusMazes::LAYOUT_SHORT[@layout_index]
  end

  def difficulty_name
    TheseusMazes.difficulty_label(@difficulty)
  end

  def behavior_name
    TheseusSearch.label(@behavior)
  end

  def option_label(index)
    if compact?
      case index
      when 0 then 'Rand'
      when 1 then layout_short_name
      when 2 then TheseusMazes::DIFFICULTY_SHORT[@difficulty]
      else TheseusSearch.short_label(@behavior)
      end
    else
      case index
      when 0 then 'Randomize'
      when 1 then "Maze: #{layout_name}"
      when 2 then "Diff: #{difficulty_name}"
      else "Search: #{TheseusSearch.short_label(@behavior)}"
      end
    end
  end

  def reset_run_progress
    @winner = -1
    @turn = 0
    @solved = false
    @solved_tick = 0
    @retracing = false
    @steps = 0
    @moves = 0
    @bumps = 0
    @timeouts = 0
    @trail = []
  end

  def install_maze(maze, start_index, goal_index, message)
    stop_animation
    cancel_motion
    @machine = TheseusMachine.new(maze, TheseusCell.from_index(start_index),
                                  TheseusCell.from_index(goal_index),
                                  TheseusSearch.turn_direction(@behavior))
    @start_cell = TheseusCell.from_index(start_index)
    @goal_cell = TheseusCell.from_index(goal_index)
    @cursor = start_index
    reset_run_progress
    @rng = TheseusRng.new(@random_seed)
    @message = message
    invalidate
  end

  def load_layout(index)
    safe = index.clamp(0, TheseusMazes::LAYOUT_COUNT - 1)
    @layout_index = safe
    @layout_random = false
    maze = TheseusMazes.maze_for_layout(safe)
    install_maze(maze, 0, TheseusRules::N_CELLS - 1, "Layout: #{TheseusMazes.layout_label(safe)}")
  end

  def wrapped_index(value, count)
    result = value % count
    result += count if result < 0
    result
  end

  def cycle_layout(direction = 1)
    load_layout(wrapped_index(@layout_index + direction, TheseusMazes::LAYOUT_COUNT))
  end

  def randomize_maze
    @maze_seed += 1
    seed = (@random_seed + (@maze_seed * 2_654_435_761)) & 0xFFFFFFFF
    result = TheseusMazes.generate(@difficulty, seed)
    @layout_random = true
    install_maze(result.maze, result.start_cell.index, result.goal_cell.index,
                 "Random maze: #{difficulty_name} (path #{result.path_length})")
    @rng = TheseusRng.new(seed)
  end

  def cycle_difficulty(direction = 1)
    @difficulty = wrapped_index(@difficulty + direction, TheseusMazes::DIFFICULTY_COUNT)
    @message = "Random difficulty: #{difficulty_name}. Press Randomize for a new maze."
    invalidate
  end

  def cycle_behavior(direction = 1)
    choose_behavior(wrapped_index(@behavior + direction, TheseusSearch::COUNT))
  end

  def choose_behavior(index)
    safe = index.clamp(0, TheseusSearch::COUNT - 1)
    return if safe == @behavior

    stop_animation
    cancel_motion
    @behavior = safe
    maze = @machine.maze
    @machine = TheseusMachine.new(maze, @start_cell, @goal_cell,
                                  TheseusSearch.turn_direction(@behavior))
    reset_run_progress
    @cursor = @start_cell.index
    @rng = TheseusRng.new(@random_seed)
    @message = "Search: #{behavior_name}"
    invalidate
  end

  def option_key?(event)
    case event.name
    when 'g', 'G' then randomize_maze
    when 'm', 'M' then cycle_layout(event.shift ? -1 : 1)
    when 'd', 'D' then cycle_difficulty(event.shift ? -1 : 1)
    when 'b', 'B' then cycle_behavior(event.shift ? -1 : 1)
    else return false
    end
    true
  end

  def activate_option(index)
    case index
    when 0 then randomize_maze
    when 1 then cycle_layout(1)
    when 2 then cycle_difficulty(1)
    when 3 then cycle_behavior(1)
    end
  end

  def policy_step
    return nil if @machine.status == TheseusRules::SOLVED

    if TheseusSearch.historical?(@behavior)
      @machine.autopilot_step
    else
      direction = TheseusSearch.next_direction(@behavior, @machine, @rng)
      @machine.apply(direction)
    end
  end

  def running_policy_text
    case @behavior
    when TheseusSearch::HISTORICAL_CCW then "Running Shannon's autopilot (CCW)..."
    when TheseusSearch::RANDOM_OPEN then 'Running Random walker...'
    when TheseusSearch::WALL_FOLLOWER then 'Running Wall follower...'
    else "Running Shannon's autopilot..."
    end
  end
end
