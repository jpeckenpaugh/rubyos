# Byte-Y-Mice: a tick-driven maze-chase game. The player is a mouse eating
# crumbs and cheese in a 15x19 maze while cats and other creatures roam.
# Power-ups grant temporary abilities, and some creatures turn friendly under
# explicit, deterministic conditions.
#
# Pure rules ported from ldlt-bym 0.1.3 in ldlt-games, crate crates/ldlt-bym,
# revision b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-bym
#
# Copyright (c) 2026 Jarad Peckenpaugh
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
# Allocation/timing note: the reference crate is no_std and allocates only in
# its tests. This port keeps the same fixed-size state in flat Ruby arrays and
# mutable preallocated event/creature records, so ByteYGame#step allocates no
# Ruby objects in steady state. The desktop app pumps at most two queued actions per
# frame rather than running an unbounded loop in draw or tick.

# One player action. Directions are 0 up, 1 down, 2 left, 3 right, 4 none;
# kinds are 0 move, 1 jump, 2 wait. The constants below are reused by the UI,
# so queueing an action never creates an object.
class ByteYAction
  MOVE = 0
  JUMP = 1
  WAIT = 2

  attr_reader :kind, :dir

  def initialize(kind, dir)
    @kind = kind
    @dir = dir
  end

  def wait? = @kind == WAIT

  def ==(other)
    other.is_a?(ByteYAction) && other.kind == @kind && other.dir == @dir
  end
end

# A mutable event slot, preallocated by the game's event log.
class ByteYEvent
  attr_accessor :kind, :pos, :creature_kind, :lives, :score

  def initialize
    @kind = :nothing
    @pos = -1
    @creature_kind = -1
    @lives = 0
    @score = 0
  end
end

# One creature's explicit state. The game owns a fixed pool of MAX_CREATURES.
class ByteYCreature
  attr_accessor :kind, :pos, :home, :dir, :scared, :respawn, :timer, :alive

  def initialize
    @kind = 0
    @pos = 0
    @home = 0
    @dir = 4
    @scared = 0
    @respawn = 0
    @timer = 0
    @alive = true
  end
end

# A level definition: 15 rows of 19-column ASCII art.
class ByteYLevel
  attr_reader :rows, :cols, :map

  def initialize(rows, cols, map)
    @rows = rows
    @cols = cols
    @map = map
  end
end

# Byte-Y-Mice rules engine. No display, input, clock or random draws are used
# by the rules; seed only initializes the optional LCG kept by the reference.
class ByteYEngine
  ROWS = 15
  COLS = 19
  CELLS = ROWS * COLS
  MAX_CREATURES = 12
  MAX_EVENTS = 16

  BITE_BACK_TICKS = 40
  SHIELD_TICKS = 50
  SPEED_TICKS = 35
  BOOTS_COOLDOWN = 10
  BOOTS_CHARGES_ON_PICKUP = 2
  CAT_SCARED_TICKS = 40
  CAT_RESPAWN_TICKS = 20
  START_LIVES = 3

  WALL = 0
  EMPTY = 1
  CRUMB = 2
  CHEESE = 3
  SHIELD = 4
  SPEED = 5
  BOOTS = 6

  UP = 0
  DOWN = 1
  LEFT = 2
  RIGHT = 3
  NONE = 4
  DIRS = [UP, LEFT, DOWN, RIGHT].freeze
  DR = [-1, 1, 0, 0, 0].freeze
  DC = [0, 0, -1, 1, 0].freeze
  OPPOSITE = [DOWN, UP, RIGHT, LEFT, NONE].freeze
  TURN_LEFT = [LEFT, RIGHT, DOWN, UP, NONE].freeze
  TURN_RIGHT = [RIGHT, LEFT, UP, DOWN, NONE].freeze

  CAT = 0
  DOG = 1
  SQUIRREL = 2
  SNAKE = 3
  HAWK = 4
  OWL = 5
  KIND_NAMES = %w[cat dog squirrel snake hawk owl].freeze
  INITIAL_DIRS = [LEFT, RIGHT, UP, RIGHT, LEFT, DOWN].freeze

  PLAYING = 0
  WON = 1
  GAME_OVER = 2
  STATUS_NAMES = %w[playing won game_over].freeze

  MOVE_ACTIONS = [
    ByteYAction.new(ByteYAction::MOVE, UP), ByteYAction.new(ByteYAction::MOVE, DOWN),
    ByteYAction.new(ByteYAction::MOVE, LEFT), ByteYAction.new(ByteYAction::MOVE, RIGHT),
    ByteYAction.new(ByteYAction::MOVE, NONE)
  ].freeze
  JUMP_ACTIONS = [
    ByteYAction.new(ByteYAction::JUMP, UP), ByteYAction.new(ByteYAction::JUMP, DOWN),
    ByteYAction.new(ByteYAction::JUMP, LEFT), ByteYAction.new(ByteYAction::JUMP, RIGHT),
    ByteYAction.new(ByteYAction::JUMP, NONE)
  ].freeze
  WAIT_ACTION = ByteYAction.new(ByteYAction::WAIT, NONE)

  DEMO_LEVEL = ByteYLevel.new(ROWS, COLS, [
    '###################',
    '#M..#....o....#..C#',
    '#.##.#.#####.#.##.#',
    '#.#..#...#...#..#.#',
    '#.o..#.S.#.V.#..o.#',
    '#....#...D...#....#',
    '#.####.#####.####.#',
    '#......#Q#......H.#',
    '#.####.#####.####.#',
    '#....#...N...#....#',
    '#.o..#.#.#.#.#..o.#',
    '#.#..#...#...#..#J#',
    '#.##.#.#####.#.##.#',
    '#O..#....o....#...#',
    '###################'
  ].freeze)

  DEFAULT_SEED = 0xC0FFEE
end

class ByteYGame < ByteYEngine
  attr_reader :creatures, :rng_state, :mouse, :mouse_dir, :mouse_home, :score, :lives,
              :crumbs_remaining, :status, :bite_back_ticks, :shield_ticks, :speed_ticks,
              :boots_charges, :boots_cooldown, :last_action, :creature_count

  def self.pos(row, col) = (row * COLS) + col
  def self.row_of(pos) = pos / COLS
  def self.col_of(pos) = pos % COLS
  def self.move_action(dir) = MOVE_ACTIONS[dir]
  def self.jump_action(dir) = JUMP_ACTIONS[dir]
  def self.wait_action = WAIT_ACTION
  def self.from_level(level, seed) = new(level.rows, level.cols, level.map, seed: seed)
  def self.from_ascii(rows, cols, map, seed) = new(rows, cols, map, seed: seed)

  def initialize(rows = ROWS, cols = COLS, map = DEMO_LEVEL.map, seed: DEFAULT_SEED)
    super()
    @creatures = Array.new(MAX_CREATURES) { ByteYCreature.new }
    @events = Array.new(MAX_EVENTS) { ByteYEvent.new }
    @steerer = ByteYSteerer.new(self)
    setup(rows, cols, map, seed)
  end

  def setup(rows, cols, map, seed)
    raise ArgumentError, "level must be #{ROWS}x#{COLS}" unless rows == ROWS && cols == COLS
    raise ArgumentError, "map must have #{ROWS} rows" unless map.size == ROWS

    @cells = Array.new(CELLS, WALL)
    @mouse = COLS + 1
    @mouse_home = @mouse
    @mouse_dir = NONE
    @last_action = WAIT_ACTION
    @creature_count = 0
    @score = 0
    @lives = START_LIVES
    @crumbs_remaining = 0
    @tick = 0
    @status = PLAYING
    @bite_back_ticks = 0
    @shield_ticks = 0
    @speed_ticks = 0
    @boots_charges = 0
    @boots_cooldown = 0
    @rng_state = (seed & 0xFFFFFFFF).zero? ? 0x1BAD5EED : (seed & 0xFFFFFFFF)
    @event_len = 0
    load_ascii(map)
  end

  # Rust Game::reset returns to the demo level with its default seed.
  def reset
    setup(ROWS, COLS, DEMO_LEVEL.map, DEFAULT_SEED)
    self
  end

  def reset_with_seed(level, seed)
    setup(level.rows, level.cols, level.map, seed)
    self
  end

  # ---- getters ----

  def rows = ROWS
  def cols = COLS
  def cell(pos) = @cells[pos]
  def set_cell(pos, value) = @cells[pos] = value
  def row_of(pos) = pos / COLS
  def col_of(pos) = pos % COLS
  def tick_count = @tick
  def status_name = STATUS_NAMES[@status]
  def over? = @status != PLAYING

  def creature_at(index)
    index < @creature_count ? @creatures[index] : nil
  end

  def find_creature(kind)
    index = 0
    while index < @creature_count
      creature = @creatures[index]
      return creature if creature.kind == kind

      index += 1
    end
    nil
  end

  def friendly?(creature)
    case creature.kind
    when DOG then @shield_ticks > 0
    when OWL then @last_action.wait?
    else false
    end
  end

  def event_count = @event_len
  def event_at(index) = @events[index]

  # A fresh array of the events emitted by the newest step. The event slots
  # themselves are reused by step, so callers should read them before stepping.
  def events
    result = []
    index = 0
    while index < @event_len
      result << @events[index]
      index += 1
    end
    result
  end

  # Optional seeded LCG, matching Rng in the reference crate. Rules never draw
  # from it, so a seed changes this state only.
  def rng_next_u32
    @rng_state = ((@rng_state * 1_664_525) + 1_013_904_223) & 0xFFFFFFFF
  end

  def rng_next_range(bound)
    return 0 if bound == 0

    rng_next_u32 % bound
  end

  # ---- level loading ----

  def load_ascii(map)
    @crumbs_remaining = 0
    row = 0
    while row < ROWS
      line = map[row]
      raise ArgumentError, "row #{row} must be #{COLS} columns" unless line.length == COLS

      col = 0
      while col < COLS
        ch = line[col]
        pos = (row * COLS) + col
        cell = ascii_cell(ch)
        @cells[pos] = cell
        @crumbs_remaining += 1 if [CRUMB, CHEESE].include?(cell)
        load_entity(ch, pos)
        col += 1
      end
      row += 1
    end
  end

  def ascii_cell(char)
    case char
    when '#' then WALL
    when '.' then CRUMB
    when 'o' then CHEESE
    when 'S' then SHIELD
    when 'V' then SPEED
    when 'J' then BOOTS
    else EMPTY
    end
  end

  def load_entity(char, pos)
    case char
    when 'M'
      @mouse = pos
      @mouse_home = pos
    when 'C' then add_creature(CAT, pos, LEFT)
    when 'D' then add_creature(DOG, pos, RIGHT)
    when 'Q' then add_creature(SQUIRREL, pos, UP)
    when 'N' then add_creature(SNAKE, pos, RIGHT)
    when 'H' then add_creature(HAWK, pos, LEFT)
    when 'O' then add_creature(OWL, pos, DOWN)
    end
  end

  def add_creature(kind, pos, dir)
    return if @creature_count >= MAX_CREATURES

    creature = @creatures[@creature_count]
    creature.kind = kind
    creature.pos = pos
    creature.home = pos
    creature.dir = dir
    creature.scared = 0
    creature.respawn = 0
    creature.timer = 0
    creature.alive = true
    @creature_count += 1
  end

  # ---- stepping ----

  # Advances one tick with the given action and returns self. Read events
  # afterwards; a finished game ignores the action and emits no events.
  def step(action)
    @event_len = 0
    return self unless @status == PLAYING

    @tick = (@tick + 1) & 0xFFFFFFFF
    @last_action = action
    apply_player_action(action)
    return self unless @status == PLAYING

    move_creatures
    return self unless @status == PLAYING

    tick_effects
    if @crumbs_remaining == 0
      @status = WON
      push_event(:level_cleared)
    end
    self
  end

  def apply_player_action(action)
    case action.kind
    when ByteYAction::MOVE then do_move(action.dir)
    when ByteYAction::JUMP then do_jump(action.dir)
    end
  end

  def tick_effects
    if @bite_back_ticks > 0
      @bite_back_ticks -= 1
      unscare_cats if @bite_back_ticks == 0
    end
    @shield_ticks -= 1 if @shield_ticks > 0
    @speed_ticks -= 1 if @speed_ticks > 0
    @boots_cooldown -= 1 if @boots_cooldown > 0
  end

  def unscare_cats
    index = 0
    while index < @creature_count
      creature = @creatures[index]
      creature.scared = 0 if creature.kind == CAT
      index += 1
    end
  end

  def do_move(dir)
    return if dir == NONE

    @mouse_dir = dir
    moved = try_step_mouse?(dir)
    return unless @status == PLAYING

    try_step_mouse?(dir) if moved && @speed_ticks > 0
  end

  def try_step_mouse?(dir)
    return false unless @status == PLAYING

    nxt = pos_in_dir(@mouse, dir)
    if nxt < 0 || !walkable?(nxt)
      push_event(:blocked)
      return false
    end
    @mouse = nxt
    push_event(:moved, nxt)
    collect_pickup(nxt)
    return true unless @status == PLAYING

    resolve_mouse_creature_contact
    true
  end

  def do_jump(dir)
    if dir == NONE
      push_event(:blocked)
      return
    end
    @mouse_dir = dir
    if @boots_charges == 0 || @boots_cooldown > 0
      push_event(:blocked)
      return
    end
    mid = pos_in_dir(@mouse, dir)
    landing = mid < 0 ? -1 : pos_in_dir(mid, dir)
    if mid < 0 || landing < 0 || !walkable?(landing)
      push_event(:blocked)
      return
    end
    @boots_charges -= 1
    @boots_cooldown = BOOTS_COOLDOWN
    @mouse = landing
    push_event(:jumped, landing)
    collect_pickup(landing)
    return unless @status == PLAYING

    resolve_mouse_creature_contact
  end

  def collect_pickup(pos)
    case @cells[pos]
    when CRUMB
      @cells[pos] = EMPTY
      @score = sat_add_u16(@score, 10)
      @crumbs_remaining = @crumbs_remaining > 0 ? @crumbs_remaining - 1 : 0
      push_crumb_event(pos)
    when CHEESE
      eat_cheese(pos)
    when SHIELD
      @cells[pos] = EMPTY
      @shield_ticks = SHIELD_TICKS
      push_event(:got_shield, pos)
    when SPEED
      @cells[pos] = EMPTY
      @speed_ticks = SPEED_TICKS
      push_event(:got_speed, pos)
    when BOOTS
      @cells[pos] = EMPTY
      @boots_charges = sat_add_u8(@boots_charges, BOOTS_CHARGES_ON_PICKUP)
      @boots_cooldown = 0
      push_event(:got_boots, pos)
    end
  end

  def eat_cheese(pos)
    @cells[pos] = EMPTY
    @score = sat_add_u16(@score, 50)
    @crumbs_remaining = @crumbs_remaining > 0 ? @crumbs_remaining - 1 : 0
    @bite_back_ticks = BITE_BACK_TICKS
    index = 0
    while index < @creature_count
      creature = @creatures[index]
      if creature.kind == CAT && creature.alive && creature.respawn == 0
        creature.scared = CAT_SCARED_TICKS
        creature.dir = OPPOSITE[creature.dir]
      end
      index += 1
    end
    push_event(:ate_cheese, pos)
  end

  # ---- contact ----

  def resolve_mouse_creature_contact
    index = 0
    while index < @creature_count
      break unless @status == PLAYING

      creature = @creatures[index]
      if creature.alive && creature.respawn == 0 && creature.pos == @mouse
        apply_contact(index, creature.kind, creature.pos, creature.scared)
      end
      index += 1
    end
  end

  def apply_contact(index, kind, pos, scared)
    case kind
    when CAT
      if scared > 0
        bite_cat(index, kind, pos)
      else
        harm_by(kind, pos)
      end
    when DOG, OWL
      if friendly_kind?(kind)
        push_event(:friend_nudge, pos, kind)
      else
        harm_by(kind, pos)
      end
    when SNAKE, HAWK
      harm_by(kind, pos)
    end
  end

  def bite_cat(index, kind, pos)
    @score = sat_add_u16(@score, 200)
    cat = @creatures[index]
    cat.respawn = CAT_RESPAWN_TICKS
    cat.scared = 0
    cat.pos = cat.home
    cat.dir = UP
    push_event(:bit_cat, pos, kind)
  end

  def friendly_kind?(kind)
    case kind
    when DOG then @shield_ticks > 0
    when OWL then @last_action.wait?
    else false
    end
  end

  def harm_by(kind, pos)
    if @shield_ticks > 0
      @shield_ticks = 0
      push_event(:shield_absorbed, pos, kind)
      return
    end
    push_event(:hit_by, pos, kind)
    lose_life
  end

  def lose_life
    @lives -= 1 if @lives > 0
    push_event(:life_lost, -1, -1, @lives)
    if @lives == 0
      @status = GAME_OVER
      push_event(:game_over)
    else
      reset_positions
    end
  end

  def reset_positions
    @mouse = @mouse_home
    @mouse_dir = NONE
    @last_action = WAIT_ACTION
    @bite_back_ticks = 0
    @shield_ticks = 0
    @speed_ticks = 0
    @boots_cooldown = 0
    index = 0
    while index < @creature_count
      creature = @creatures[index]
      creature.pos = creature.home
      creature.scared = 0
      creature.respawn = 0
      creature.timer = 0
      creature.alive = true
      creature.dir = initial_dir(creature.kind)
      index += 1
    end
  end

  def initial_dir(kind) = INITIAL_DIRS[kind]

  # ---- creature movement ----

  def move_creatures
    index = 0
    while index < @creature_count
      break unless @status == PLAYING

      creature = @creatures[index]
      index = move_one_creature(index, creature)
    end
  end

  def move_one_creature(index, creature)
    return index + 1 unless creature.alive

    if creature.respawn > 0
      creature.respawn -= 1
      if creature.respawn == 0
        creature.pos = creature.home
        creature.scared = 0
      end
      return index + 1
    end
    moved = case creature.kind
            when CAT then @steerer.move_cat?(creature)
            when DOG then @steerer.move_dog?(creature)
            when SQUIRREL then @steerer.move_squirrel?(creature)
            when SNAKE then @steerer.move_snake?(creature)
            when HAWK then @steerer.move_hawk?(creature)
            else @steerer.move_owl?(creature)
            end
    if moved && creature.alive && creature.respawn == 0 && creature.pos == @mouse
      apply_contact(index, creature.kind, creature.pos, creature.scared)
    end
    index + 1
  end

  # ---- small helpers ----

  def pos_in_dir(pos, dir)
    row = row_of(pos) + DR[dir]
    col = col_of(pos) + DC[dir]
    return -1 if row < 0 || row >= ROWS || col < 0 || col >= COLS

    (row * COLS) + col
  end

  def walkable?(pos)
    @cells[pos] != WALL
  end

  def manhattan(a, b)
    (row_of(a) - row_of(b)).abs + (col_of(a) - col_of(b)).abs
  end

  def sat_add_u16(value, amount)
    sum = value + amount
    sum > 65_535 ? 65_535 : sum
  end

  def sat_add_u8(value, amount)
    sum = value + amount
    sum > 255 ? 255 : sum
  end

  def push_crumb_event(pos)
    return if @event_len >= MAX_EVENTS

    push_event(:ate_crumb, pos)
    @events[@event_len - 1].score = 10
  end

  # Pushes an event into the fixed 16-slot log; extra events are dropped just
  # like EventLog::push in the reference.
  def push_event(kind, pos = -1, creature_kind = -1, lives = 0)
    return if @event_len >= MAX_EVENTS

    event = @events[@event_len]
    event.kind = kind
    event.pos = pos
    event.creature_kind = creature_kind
    event.lives = lives
    event.score = 0
    @event_len += 1
  end
end

# Steering and creature movement helpers for ByteYGame. ByteYGame owns the
# fixed state; this object only reads and moves it, allocating nothing per tick.
class ByteYSteerer < ByteYEngine
  def initialize(game)
    super()
    @game = game
  end

  def move_cat?(creature)
    dir = if creature.scared > 0
            pick_dir_away(creature.pos, creature.dir, @game.mouse)
          else
            pick_dir_toward(creature.pos, creature.dir, @game.mouse)
          end
    step_creature?(creature, dir)
  end

  def move_dog?(creature)
    return false if @game.shield_ticks > 0

    step_creature?(creature, pick_dir_toward(creature.pos, creature.dir, @game.mouse))
  end

  def move_squirrel?(creature)
    if creature.timer == 0
      creature.timer = 1
      return false
    end
    creature.timer = 0
    dir = pick_dir_toward_crumb(creature.pos, creature.dir)
    previous = creature.pos
    moved = step_creature?(creature, dir)
    relocate_crumb(creature, previous) if moved
    moved
  end

  def relocate_crumb(creature, previous)
    here = creature.pos
    return unless @game.cell(here) == CRUMB && previous != @game.mouse && @game.cell(previous) == EMPTY

    @game.set_cell(here, EMPTY)
    @game.set_cell(previous, CRUMB)
  end

  def move_snake?(creature)
    if creature.timer == 0
      creature.timer = 1
      return false
    end
    creature.timer = 0
    forward = creature.dir
    return step_creature?(creature, forward) if can_step_creature?(creature.pos, forward)

    reverse = OPPOSITE[forward]
    return false unless can_step_creature?(creature.pos, reverse)

    creature.dir = reverse
    step_creature?(creature, reverse)
  end

  def move_hawk?(creature)
    swoop = aligned_dir(creature.pos, @game.mouse)
    return hawk_swoop(creature, swoop) if swoop != NONE

    creature.timer -= 1 if creature.timer > 0
    forward = creature.dir
    return step_creature?(creature, forward) if can_step_creature?(creature.pos, forward)

    reverse = OPPOSITE[forward]
    if can_step_creature?(creature.pos, reverse)
      creature.dir = reverse
      return step_creature?(creature, reverse)
    end
    step_creature?(creature, pick_dir_patrol(creature.pos, creature.dir))
  end

  def hawk_swoop(creature, swoop)
    moved = false
    count = 0
    while count < 2
      break if creature.pos == @game.mouse

      nxt = @game.pos_in_dir(creature.pos, swoop)
      break if nxt < 0 || !@game.walkable?(nxt)

      creature.pos = nxt
      creature.dir = swoop
      moved = true
      count += 1
    end
    moved
  end

  def move_owl?(creature)
    if creature.timer == 0
      creature.timer = 1
      return false
    end
    creature.timer = 0
    forward = creature.dir
    return step_creature?(creature, forward) if can_step_creature?(creature.pos, forward)

    dir = TURN_LEFT[forward]
    return turn_owl?(creature, dir) if can_step_creature?(creature.pos, dir)

    dir = TURN_RIGHT[forward]
    return turn_owl?(creature, dir) if can_step_creature?(creature.pos, dir)

    turn_owl?(creature, OPPOSITE[forward])
  end

  def turn_owl?(creature, dir)
    return false unless can_step_creature?(creature.pos, dir)

    creature.dir = dir
    step_creature?(creature, dir)
  end

  def can_step_creature?(pos, dir)
    nxt = @game.pos_in_dir(pos, dir)
    nxt >= 0 && @game.walkable?(nxt)
  end

  def step_creature?(creature, dir)
    return false if dir == NONE

    nxt = @game.pos_in_dir(creature.pos, dir)
    return false if nxt < 0 || !@game.walkable?(nxt)

    creature.pos = nxt
    creature.dir = dir
    true
  end

  # ---- steering ----

  def pick_dir_toward(pos, current, target)
    best_dir = NONE
    best_dist = 32_767
    if current != NONE
      nxt = @game.pos_in_dir(pos, current)
      if nxt >= 0 && @game.walkable?(nxt)
        best_dist = @game.manhattan(nxt, target) - 1
        best_dir = current
      end
    end
    index = 0
    while index < 4
      dir = DIRS[index]
      nxt = @game.pos_in_dir(pos, dir)
      if nxt >= 0 && @game.walkable?(nxt)
        score = @game.manhattan(nxt, target) + (dir == current ? -1 : 0)
        if best_dir == NONE || score < best_dist
          best_dist = score
          best_dir = dir
        end
      end
      index += 1
    end
    return best_dir if best_dir != NONE

    first_walkable_dir(pos)
  end

  def pick_dir_away(pos, current, target)
    best_dir = NONE
    best_dist = -32_768
    if current != NONE
      nxt = @game.pos_in_dir(pos, current)
      if nxt >= 0 && @game.walkable?(nxt)
        best_dist = @game.manhattan(nxt, target) + 1
        best_dir = current
      end
    end
    index = 0
    while index < 4
      dir = DIRS[index]
      nxt = @game.pos_in_dir(pos, dir)
      if nxt >= 0 && @game.walkable?(nxt)
        score = @game.manhattan(nxt, target) + (dir == current ? 1 : 0)
        if best_dir == NONE || score > best_dist
          best_dist = score
          best_dir = dir
        end
      end
      index += 1
    end
    return best_dir if best_dir != NONE

    first_walkable_dir(pos)
  end

  def pick_dir_toward_crumb(pos, current)
    dir = adjacent_crumb_dir(pos, current)
    return dir if dir != NONE

    dir = nearest_crumb_dir(pos, current)
    return dir if dir != NONE

    pick_dir_patrol(pos, current)
  end

  def adjacent_crumb_dir(pos, current)
    return current if current != NONE && crumb_in_dir?(pos, current)

    index = 0
    while index < 4
      dir = DIRS[index]
      return dir if crumb_in_dir?(pos, dir)

      index += 1
    end
    NONE
  end

  def crumb_in_dir?(pos, dir)
    nxt = @game.pos_in_dir(pos, dir)
    nxt >= 0 && @game.walkable?(nxt) && @game.cell(nxt) == CRUMB
  end

  def nearest_crumb_dir(pos, current)
    target = -1
    best = 32_767
    candidate = 0
    while candidate < CELLS
      if @game.cell(candidate) == CRUMB
        dist = @game.manhattan(pos, candidate)
        if dist < best
          best = dist
          target = candidate
        end
      end
      candidate += 1
    end
    target < 0 ? NONE : pick_dir_toward(pos, current, target)
  end

  def pick_dir_patrol(pos, current)
    return current if current != NONE && can_step_creature?(pos, current)

    first_walkable_dir(pos)
  end

  def first_walkable_dir(pos)
    index = 0
    while index < 4
      dir = DIRS[index]
      return dir if can_step_creature?(pos, dir)

      index += 1
    end
    NONE
  end

  def aligned_dir(from, to)
    return NONE if from == to

    from_row = @game.row_of(from)
    from_col = @game.col_of(from)
    to_row = @game.row_of(to)
    to_col = @game.col_of(to)
    if from_row == to_row
      return aligned_line(from, to, to_col > from_col ? RIGHT : LEFT)
    end
    return aligned_line(from, to, to_row > from_row ? DOWN : UP) if from_col == to_col

    NONE
  end

  def aligned_line(from, to, dir)
    pos = from
    remaining = CELLS
    while remaining > 0
      nxt = @game.pos_in_dir(pos, dir)
      return NONE if nxt < 0 || !@game.walkable?(nxt)
      return dir if nxt == to

      pos = nxt
      remaining -= 1
    end
    NONE
  end
end

# The native RubyOS interface for Byte-Y-Mice. It owns one ByteYGame, queues
# key actions, pumps at most MAX_STEPS_PER_FRAME actions per frame (never in
# draw), and repaints only the cells that changed on the last tick.
class ByteYMice < App
  WAIT_BUTTON = 0
  NEW_BUTTON = 1
  BUTTON_LABELS = ['Wait', 'New Game'].freeze
  BUTTON_WIDTHS = [62, 92].freeze
  BUTTON_H = 28
  BUTTON_GAP = 8
  MAX_QUEUE = 8
  MAX_STEPS_PER_FRAME = 2

  FLOOR_A = 0xFF151821
  FLOOR_B = 0xFF191D28
  WALL_A = 0xFF343B52
  WALL_B = 0xFF454F6E
  MOUSE_COLOR = 0xFFF472B6
  MOUSE_EAR = 0xFFFBCFE8
  CRUMB_COLOR = 0xFFE7D3B3
  CHEESE_COLOR = 0xFFF59E0B
  SHIELD_COLOR = 0xFF38BDF8
  SPEED_COLOR = 0xFFA3E635
  BOOTS_COLOR = 0xFFC084FC
  FRIEND_COLOR = 0xFF86EFAC
  CAT_COLOR = 0xFFFB923C
  SCARED_CAT_COLOR = 0xFF93C5FD
  DOG_COLOR = 0xFFFACC15
  SQUIRREL_COLOR = 0xFFB45309
  SNAKE_COLOR = 0xFF22C55E
  HAWK_COLOR = 0xFFD946EF
  OWL_COLOR = 0xFF60A5FA
  EYE_COLOR = 0xFF111827
  CREATURE_GLYPHS = %w[C D Q N H O].freeze
  CREATURE_COLORS = [CAT_COLOR, DOG_COLOR, SQUIRREL_COLOR, SNAKE_COLOR, HAWK_COLOR, OWL_COLOR].freeze
  PICKUP_GLYPHS = { 4 => 'S', 5 => 'V', 6 => 'J' }.freeze

  attr_reader :game, :seed

  def title = 'Byte-Y-Mice'
  def icon_glyph = 'Y'
  def icon_color = 0xFFEC4899
  def initial_size = [620, 560]

  def initialize
    super
    @seed = ByteYGame::DEFAULT_SEED
    @game = ByteYGame.from_level(ByteYGame::DEMO_LEVEL, @seed)
    @queue = []
    @jump_armed = false
    @hot_button = -1
    @focus_button = -1
    @focused = true
    @redraw_all = true
    @header_stale = true
    @message = ''
    @dirty_cells = []
    @dirty_mark = Array.new(ByteYGame::CELLS, false)
    @old_creature_pos = Array.new(ByteYGame::MAX_CREATURES, 0)
  end

  # ---- actions ----

  def new_game(seed = ByteYGame::DEFAULT_SEED)
    @seed = seed
    @game = ByteYGame.from_level(ByteYGame::DEMO_LEVEL, seed)
    @queue.clear
    @jump_armed = false
    @message = ''
    @redraw_all = true
    @dirty_cells.clear
    @dirty_mark.fill(false)
    header_changed
  end

  def queue_action(action)
    return if @game.over? || @queue.size >= MAX_QUEUE

    @queue << action
    invalidate
  end

  def perform_action(action)
    old_mouse = @game.mouse
    count = @game.creature_count
    index = 0
    while index < count
      @old_creature_pos[index] = @game.creature_at(index).pos
      index += 1
    end
    @message = ''
    @game.step(action)
    mark_dirty(old_mouse)
    mark_dirty(@game.mouse)
    index = 0
    while index < @game.creature_count
      mark_dirty(@old_creature_pos[index])
      mark_dirty(@game.creature_at(index).pos)
      index += 1
    end
    read_events
    @header_stale = true
    invalidate
  end

  def read_events
    index = 0
    while index < @game.event_count
      event = @game.event_at(index)
      mark_dirty(event.pos) if event.pos >= 0
      text = event_message(event)
      @message = text unless text.empty?
      index += 1
    end
  end

  def event_message(event)
    case event.kind
    when :blocked then 'Blocked.'
    when :ate_crumb then 'Crumb! +10'
    when :ate_cheese then 'Cheese! Cats are scared.'
    when :got_shield then 'Shield up!'
    when :got_speed then 'Speed boost!'
    when :got_boots then 'Jumpy boots! J or Space jumps.'
    when :bit_cat then 'Bit a cat! +200'
    when :shield_absorbed then "Shield absorbed the #{kind_name(event.creature_kind)}."
    when :hit_by then "Hit by a #{kind_name(event.creature_kind)}!"
    when :friend_nudge then "A friendly #{kind_name(event.creature_kind)} says hi."
    when :level_cleared then 'Level cleared!'
    when :game_over then 'Game over.'
    else ''
    end
  end

  def kind_name(kind)
    ByteYGame::KIND_NAMES[kind]
  end

  # ---- events ----

  # The engine advances from tick in bounded slices, never from draw.
  def tick
    focused = RubyOS.wm.focused == window
    if focused != @focused
      @focused = focused
      @redraw_all = true if focused
      header_changed
    end
    return unless @focused

    steps = 0
    while steps < MAX_STEPS_PER_FRAME && !@queue.empty? && !@game.over?
      perform_action(@queue.shift)
      steps += 1
    end
    @queue.clear if @game.over?
  end

  def resized(_width, _height)
    @redraw_all = true
    invalidate
  end

  def key(event)
    name = event.name
    case name
    when 'tab'
      cycle_focus(event.shift ? -1 : 1)
    when 'esc'
      @jump_armed = false
      @focus_button = -1
      header_changed
    when 'enter'
      activate_button(@focus_button) if @focus_button >= 0
    when 'n', 'r'
      new_game
    when 'j'
      @jump_armed = !@jump_armed
      header_changed
    when 'space'
      jump_facing
    when '.', 'z'
      queue_action(ByteYGame.wait_action)
    else
      direction_key(name, event.shift)
    end
  end

  def direction_key(name, shift)
    dir = direction_for(name)
    return if dir < 0

    if @jump_armed || shift
      @jump_armed = false
      queue_action(ByteYGame.jump_action(dir))
      header_changed
    else
      queue_action(ByteYGame.move_action(dir))
    end
  end

  def direction_for(name)
    case name
    when 'up', 'w' then ByteYGame::UP
    when 'down', 's' then ByteYGame::DOWN
    when 'left', 'a' then ByteYGame::LEFT
    when 'right', 'd' then ByteYGame::RIGHT
    else -1
    end
  end

  def jump_facing
    dir = @game.mouse_dir
    dir = ByteYGame::RIGHT if dir == ByteYGame::NONE
    @jump_armed = false
    queue_action(ByteYGame.jump_action(dir))
    header_changed
  end

  def cycle_focus(delta)
    return unless show_buttons?

    @focus_button = if @focus_button < 0
                      delta > 0 ? 0 : BUTTON_LABELS.size - 1
                    else
                      (@focus_button + delta) % BUTTON_LABELS.size
                    end
    header_changed
  end

  def mouse(event)
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    button = button_at(event.x, event.y)
    case event.kind
    when 'move' then hover(button)
    when 'down' then activate_button(button) if button >= 0
    end
  end

  def clear_hover
    return if @hot_button < 0

    @hot_button = -1
    header_changed
  end

  def hover(button)
    return if button == @hot_button

    @hot_button = button
    header_changed
  end

  def activate_button(index)
    if index == NEW_BUTTON
      new_game
    elsif index == WAIT_BUTTON
      queue_action(ByteYGame.wait_action)
    end
  end

  def header_changed
    @header_stale = true
    invalidate
  end

  def mark_dirty(pos)
    return if pos < 0 || @dirty_mark[pos]

    @dirty_mark[pos] = true
    @dirty_cells << pos
  end

  # ---- geometry ----

  def compact? = width < 420 || height < 250
  def margin = compact? ? 6 : 12
  def header_h = compact? ? 24 : 62
  def footer_h = compact? ? 22 : 44
  def show_buttons? = !compact? && width >= 420

  def cell_size
    across = (width - (2 * margin)) / ByteYGame::COLS
    down = (height - header_h - footer_h - 4) / ByteYGame::ROWS
    size = across < down ? across : down
    size < 1 ? 1 : size
  end

  def board_w = ByteYGame::COLS * cell_size
  def board_h = ByteYGame::ROWS * cell_size
  def board_left = (width - board_w) / 2

  def board_top
    top = header_h + ((height - header_h - footer_h - board_h) / 2)
    top < header_h ? header_h : top
  end

  def cell_x(pos) = board_left + ((pos % ByteYGame::COLS) * cell_size)
  def cell_y(pos) = board_top + ((pos / ByteYGame::COLS) * cell_size)

  def button_rect(index)
    new_x = width - margin - BUTTON_WIDTHS[NEW_BUTTON]
    x = index == NEW_BUTTON ? new_x : new_x - BUTTON_GAP - BUTTON_WIDTHS[WAIT_BUTTON]
    width_i = BUTTON_WIDTHS[index]
    [x, 10, width_i, BUTTON_H]
  end

  def button_at(x, y)
    return -1 unless show_buttons?

    index = 0
    while index < BUTTON_LABELS.size
      return index if UI.inside?(button_rect(index), x, y)

      index += 1
    end
    -1
  end

  # ---- drawing ----

  def draw(canvas)
    if @redraw_all
      @redraw_all = false
      @dirty_cells.clear
      @dirty_mark.fill(false)
      canvas.clear(Theme::WINDOW)
      draw_board_base(canvas)
      pos = 0
      while pos < ByteYGame::CELLS
        draw_cell(canvas, pos)
        pos += 1
      end
      @header_stale = true
      draw_header(canvas)
    else
      index = 0
      while index < @dirty_cells.size
        pos = @dirty_cells[index]
        draw_cell(canvas, pos)
        @dirty_mark[pos] = false
        index += 1
      end
      @dirty_cells.clear
      draw_header(canvas) if @header_stale
    end
  end

  def draw_board_base(canvas)
    canvas.rrect(board_left - 2, board_top - 2, board_w + 4, board_h + 4, 4, Theme::BORDER)
  end

  def draw_header(canvas)
    @header_stale = false
    canvas.fill(0, 0, width, header_h, Theme::PANEL)
    canvas.fill(0, header_h - 1, width, 1, Theme::BORDER)
    if compact?
      line = "Score #{@game.score}  Lives #{@game.lives}  Crumbs #{@game.crumbs_remaining}"
      UI.text_fit(canvas, margin, 5, line, width - (2 * margin), Theme::TEXT, Gfx::SMALL)
      draw_footer(canvas)
      return
    end
    canvas.text(margin, 8, "Score #{@game.score}", Theme::TEXT, Gfx::TITLE)
    UI.text_fit(canvas, margin, 42, stats_line, width - (2 * margin), Theme::DIM, Gfx::SMALL)
    draw_buttons(canvas) if show_buttons?
    draw_footer(canvas)
  end

  def stats_line
    line = "Lives #{@game.lives}  •  Crumbs #{@game.crumbs_remaining}  •  Demo · seed #{format('%X', @seed)}"
    powers = powerup_line
    line = "#{line}  •  #{powers}" unless powers.empty?
    line = "#{line}  •  Paused" unless @focused
    line
  end

  def powerup_line
    parts = []
    parts << "Bite #{@game.bite_back_ticks}" if @game.bite_back_ticks > 0
    parts << "Shield #{@game.shield_ticks}" if @game.shield_ticks > 0
    parts << "Speed #{@game.speed_ticks}" if @game.speed_ticks > 0
    parts << "Jump #{@game.boots_charges}" if @game.boots_charges > 0
    parts.join('  ')
  end

  def draw_buttons(canvas)
    BUTTON_LABELS.each_with_index do |label, index|
      x, y, w, h = button_rect(index)
      primary = index == NEW_BUTTON && @game.over?
      canvas.button(x, y, w, h, label, hot: index == @hot_button, primary: primary)
      UI.focus_ring(canvas, x, y, w, h, 7) if index == @focus_button
    end
  end

  def draw_footer(canvas)
    top = height - footer_h
    canvas.fill(0, top, width, footer_h, Theme::WINDOW)
    canvas.fill(0, top, width, 1, Theme::BORDER) unless compact?
    if compact?
      UI.text_fit(canvas, margin, top + 4, status_text, width - (2 * margin), status_color, Gfx::SMALL)
      return
    end
    UI.text_fit(canvas, margin, top + 6, status_text, width - (2 * margin), status_color, Gfx::UI)
    hint = 'Arrows/WASD move  •  Space jump  •  J + direction  •  . wait  •  N new game'
    UI.text_fit(canvas, margin, top + 26, hint, width - (2 * margin), Theme::DIM, Gfx::SMALL)
  end

  def status_text
    return 'Paused — window not focused. Click to continue.' unless @focused
    return "Level cleared in #{@game.tick_count} ticks! N starts a new game." if @game.status == ByteYGame::WON
    return 'Game over. N or New Game starts again.' if @game.status == ByteYGame::GAME_OVER
    return 'Jump: choose a direction (arrows/WASD), Esc cancels.' if @jump_armed
    return @message unless @message.empty?

    'Eat all crumbs and cheese. Press . to wait a tick.'
  end

  def status_color
    return Theme::YELLOW unless @focused
    return Theme::GREEN if @game.status == ByteYGame::WON
    return 0xFFFF6B95 if @game.status == ByteYGame::GAME_OVER
    return Theme::BLUE if @jump_armed

    @message.empty? ? Theme::DIM : Theme::TEXT
  end

  def draw_cell(canvas, pos)
    x = cell_x(pos)
    y = cell_y(pos)
    size = cell_size
    cell = @game.cell(pos)
    if cell == ByteYGame::WALL
      draw_wall(canvas, x, y, size)
    else
      checker = (((pos % ByteYGame::COLS) + (pos / ByteYGame::COLS)) & 1) == 0
      canvas.fill(x, y, size, size, checker ? FLOOR_A : FLOOR_B)
      draw_pickup(canvas, cell, x, y, size) if cell >= ByteYGame::CRUMB
    end
    draw_creatures(canvas, pos, x, y, size)
    draw_mouse(canvas, x, y, size) if pos == @game.mouse
  end

  def draw_wall(canvas, x, y, size)
    if size < 8
      canvas.fill(x, y, size, size, WALL_A)
      return
    end
    radius = [size / 5, 2].max
    canvas.fill(x, y, size, size, FLOOR_B)
    canvas.rrect(x + 1, y + 1, size - 2, size - 2, radius, WALL_A)
    canvas.fill(x + 3, y + 2, size - 6, 1, WALL_B)
  end

  def draw_pickup(canvas, cell, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    case cell
    when ByteYGame::CRUMB
      canvas.circle(cx, cy, [size / 8, 1].max, CRUMB_COLOR)
    when ByteYGame::CHEESE
      draw_cheese(canvas, cx, cy, size)
    when ByteYGame::SHIELD
      draw_powerup(canvas, cx, cy, x, y, size, SHIELD_COLOR, 'S')
    when ByteYGame::SPEED
      draw_powerup(canvas, cx, cy, x, y, size, SPEED_COLOR, 'V')
    when ByteYGame::BOOTS
      draw_powerup(canvas, cx, cy, x, y, size, BOOTS_COLOR, 'J')
    end
  end

  def draw_cheese(canvas, cx, cy, size)
    if size >= 12
      r = size / 4
      canvas.tri(cx - r, cy + (r / 2), cx + r, cy + (r / 2), cx, cy - r, CHEESE_COLOR)
      canvas.fill(cx - 1, cy, 3, 2, FLOOR_B)
    else
      canvas.fill(cx - 1, cy - 1, [size / 4, 2].max, [size / 4, 2].max, CHEESE_COLOR)
    end
  end

  def draw_powerup(canvas, cx, cy, x, y, size, color, glyph)
    radius = [size / 4, 1].max
    canvas.circle(cx, cy, radius, color)
    font = cell_font(size)
    canvas.text_center(x, y, size, size, glyph, EYE_COLOR, font) if font && size >= 14
  end

  def draw_creatures(canvas, pos, x, y, size)
    index = 0
    while index < @game.creature_count
      creature = @game.creature_at(index)
      draw_creature(canvas, creature, x, y, size) if creature.pos == pos
      index += 1
    end
  end

  def draw_creature(canvas, creature, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    color = CREATURE_COLORS[creature.kind]
    color = SCARED_CAT_COLOR if creature.kind == ByteYGame::CAT && creature.scared > 0
    radius = [size / 3, 1].max
    if !creature.alive || creature.respawn > 0
      draw_ghost(canvas, cx, cy, radius, color)
      return
    end
    canvas.circle(cx, cy, radius, color)
    font = cell_font(size)
    glyph = CREATURE_GLYPHS[creature.kind]
    canvas.text_center(x, y, size, size, glyph, EYE_COLOR, font) if font && creature.kind != ByteYGame::CAT
    draw_cat_face(canvas, cx, cy, size) if creature.kind == ByteYGame::CAT && size >= 12
    draw_friend_ring(canvas, x, y, size) if @game.friendly?(creature) && size >= 10
  end

  def draw_ghost(canvas, cx, cy, radius, color)
    canvas.circle(cx, cy, radius, 0x55303040)
    canvas.circle(cx, cy, [radius / 2, 1].max, color)
  end

  def draw_cat_face(canvas, cx, cy, size)
    eye = [size / 14, 1].max
    canvas.fill(cx - (size / 6), cy - (size / 10), eye, eye, EYE_COLOR)
    canvas.fill(cx + (size / 6) - eye, cy - (size / 10), eye, eye, EYE_COLOR)
  end

  def draw_friend_ring(canvas, x, y, size)
    radius = [size / 4, 2].max
    canvas.rrect_line(x + 1, y + 1, size - 2, size - 2, radius, FRIEND_COLOR)
  end

  def draw_mouse(canvas, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size >= 12
      ear = [size / 7, 2].max
      canvas.circle(cx - (size / 5), cy - (size / 5), ear, MOUSE_EAR)
      canvas.circle(cx + (size / 5), cy - (size / 5), ear, MOUSE_EAR)
      canvas.circle(cx, cy, [size / 4, 2].max, MOUSE_COLOR)
      eye = [size / 14, 1].max
      canvas.fill(cx - (size / 7), cy - eye, eye, eye, EYE_COLOR)
      canvas.fill(cx + (size / 7) - eye, cy - eye, eye, eye, EYE_COLOR)
    else
      canvas.circle(cx, cy, [size / 3, 1].max, MOUSE_COLOR)
    end
  end

  def cell_font(size)
    return Gfx::TITLE if size >= 28
    return Gfx::BOLD if size >= 18
    return Gfx::SMALL if size >= 12

    nil
  end
end
