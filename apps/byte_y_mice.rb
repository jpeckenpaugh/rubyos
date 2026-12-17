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

# UI-only palette and sprite drawing for Byte-Y-Mice. Everything here is
# derived from the game state passed in; no rules or engine state live here.
module ByteYArt
  FLOOR_A = 0xFF151821
  FLOOR_B = 0xFF191D28
  FLOOR_DOT = 0xFF232838
  WALL_A = 0xFF343B52
  WALL_B = 0xFF56617F
  WALL_SHADOW = 0xFF232838
  WALL_INNER = 0x22FFFFFF

  MOUSE_COLOR = 0xFFF472B6
  MOUSE_LIGHT = 0xFFFBCFE8
  MOUSE_DARK = 0xFFBE185D
  CRUMB_COLOR = 0xFFE7D3B3
  CRUMB_LIGHT = 0xFFFFF7E8
  CRUMB_DARK = 0xFF9A7B56
  CHEESE_COLOR = 0xFFFBBF24
  CHEESE_LIGHT = 0xFFFDE68A
  CHEESE_DARK = 0xFFB45309

  SHIELD_COLOR = 0xFF38BDF8
  SHIELD_LIGHT = 0xFFBAE6FD
  SHIELD_DARK = 0xFF0369A1
  SHIELD_HALO = 0x5538BDF8
  SPEED_COLOR = 0xFFA3E635
  SPEED_LIGHT = 0xFFD9F99D
  SPEED_DARK = 0xFF3F6212
  SPEED_HALO = 0x55A3E635
  BOOTS_COLOR = 0xFFC084FC
  BOOTS_LIGHT = 0xFFE9D5FF
  BOOTS_DARK = 0xFF7E22CE
  BOOTS_HALO = 0x55C084FC

  FRIEND_COLOR = 0xFF86EFAC
  CAT_COLOR = 0xFFFB923C
  CAT_LIGHT = 0xFFFED7AA
  CAT_DARK = 0xFF9A3412
  SCARED_CAT_COLOR = 0xFF93C5FD
  SCARED_CAT_LIGHT = 0xFFDBEAFE
  SCARED_CAT_DARK = 0xFF3B82F6
  DOG_COLOR = 0xFFFACC15
  DOG_LIGHT = 0xFFFEF08A
  DOG_DARK = 0xFF854D0E
  SQUIRREL_COLOR = 0xFFB45309
  SQUIRREL_TAIL = 0xFFF59E0B
  SQUIRREL_LIGHT = 0xFFFCD34D
  SQUIRREL_DARK = 0xFF78350F
  SNAKE_COLOR = 0xFF22C55E
  SNAKE_LIGHT = 0xFF86EFAC
  SNAKE_DARK = 0xFF166534
  HAWK_COLOR = 0xFFD946EF
  HAWK_LIGHT = 0xFFF0ABFC
  HAWK_DARK = 0xFF86198F
  OWL_COLOR = 0xFF60A5FA
  OWL_LIGHT = 0xFFBFDBFE
  OWL_DARK = 0xFF1E40AF
  EYE_COLOR = 0xFF111827
  WHITE = 0xFFF8FAFC
  BEAK_COLOR = 0xFFFDE047
  TONGUE_COLOR = 0xFFFB7185

  def self.draw_wall(canvas, x, y, size)
    if size < 8
      canvas.fill(x, y, size, size, WALL_A)
      return
    end
    radius = [size / 5, 2].max
    canvas.fill(x, y, size, size, FLOOR_B)
    canvas.rrect(x + 1, y + 1, size - 2, size - 2, radius, WALL_A)
    if size >= 10
      canvas.fill(x + 3, y + 2, size - 6, 1, WALL_B)
      canvas.fill(x + 3, y + size - 3, size - 6, 1, WALL_SHADOW)
    end
    canvas.rrect_line(x + 2, y + 2, size - 4, size - 4, [radius - 1, 1].max, WALL_INNER) if size >= 16
  end

  def self.draw_floor(canvas, x, y, size, pos)
    checker = (((pos % ByteYGame::COLS) + (pos / ByteYGame::COLS)) & 1) == 0
    canvas.fill(x, y, size, size, checker ? FLOOR_A : FLOOR_B)
    canvas.fill(x + (size / 2), y + (size / 2), 1, 1, FLOOR_DOT) if size >= 16
  end

  def self.bob_offset(phase, pos, span)
    wave = (phase + (pos % span)) & 7
    wave < 2 || wave > 5 ? -1 : 0
  end

  def self.pulse_high?(phase, pos, span)
    ((phase + (pos % span)) & 7) < 4
  end

  def self.draw_pickup(canvas, cell, x, y, size, phase, pos)
    cx = x + (size / 2)
    cy = y + (size / 2)
    case cell
    when ByteYGame::CRUMB then draw_crumb(canvas, cx, cy, size, phase, pos)
    when ByteYGame::CHEESE then draw_cheese(canvas, cx, cy, size, phase, pos)
    when ByteYGame::SHIELD, ByteYGame::SPEED, ByteYGame::BOOTS
      draw_powerup(canvas, cell, cx, cy, size, phase, pos)
    end
  end

  def self.draw_crumb(canvas, cx, cy, size, phase, pos)
    if size < 8
      canvas.circle(cx, cy, [size / 3, 1].max, CRUMB_COLOR)
      return
    end
    r = [size / 6, 1].max
    cy += bob_offset(phase, pos, 4)
    canvas.circle(cx + 1, cy + 1, r, CRUMB_DARK)
    canvas.circle(cx, cy, r, CRUMB_COLOR)
    canvas.circle(cx - (r / 3), cy - (r / 3), [r / 2, 1].max, CRUMB_LIGHT) if size >= 14
    canvas.circle(cx + r, cy - (r / 2), [r / 2, 1].max, CRUMB_COLOR) if size >= 18
  end

  def self.draw_cheese(canvas, cx, cy, size, phase, pos)
    if size < 8
      canvas.fill(cx - 1, cy - 1, 2, 2, CHEESE_COLOR)
      return
    end
    cy += bob_offset(phase, pos, 3)
    r = [size / 3, 2].max
    if size >= 14
      canvas.tri(cx - r, cy + (r / 2) + 1, cx + r, cy + (r / 2) + 1, cx, cy - r + 1, CHEESE_DARK)
      canvas.tri(cx - r, cy + (r / 2), cx + r, cy + (r / 2), cx, cy - r, CHEESE_COLOR)
      canvas.tri(cx - (r / 2), cy + (r / 6), cx + (r / 2), cy + (r / 6), cx, cy - (r / 2), CHEESE_LIGHT)
      hole = [r / 3, 1].max
      canvas.circle(cx - (r / 2), cy + (r / 4), hole, CHEESE_DARK)
      canvas.circle(cx + (r / 3), cy + (r / 3), hole, CHEESE_DARK)
    else
      canvas.tri(cx - r, cy + (r / 2), cx + r, cy + (r / 2), cx, cy - r, CHEESE_COLOR)
    end
  end

  def self.pickup_color(cell)
    case cell
    when ByteYGame::SHIELD then SHIELD_COLOR
    when ByteYGame::SPEED then SPEED_COLOR
    else BOOTS_COLOR
    end
  end

  def self.pickup_halo(cell)
    case cell
    when ByteYGame::SHIELD then SHIELD_HALO
    when ByteYGame::SPEED then SPEED_HALO
    else BOOTS_HALO
    end
  end

  def self.draw_powerup(canvas, cell, cx, cy, size, phase, pos)
    cy += bob_offset(phase, pos, 3)
    color = pickup_color(cell)
    if size < 8
      canvas.circle(cx, cy, [size / 3, 1].max, color)
      return
    end
    r = [size / 4, 2].max
    canvas.circle(cx, cy, r + (pulse_high?(phase, pos, 3) ? 2 : 1), pickup_halo(cell)) if size >= 12
    if size < 12
      canvas.circle(cx, cy, r, color)
      canvas.fill(cx - 1, cy - 1, 1, 1, WHITE)
      return
    end
    case cell
    when ByteYGame::SHIELD then draw_shield_shape(canvas, cx, cy, r)
    when ByteYGame::SPEED then draw_speed_shape(canvas, cx, cy, r)
    else draw_boots_shape(canvas, cx, cy, r)
    end
  end

  def self.draw_shield_shape(canvas, cx, cy, r)
    edge = [r / 2, 2].max
    body_h = r + (r / 2)
    canvas.rrect(cx - r, cy - r, 2 * r, body_h, edge, SHIELD_DARK)
    canvas.tri(cx - r, cy + (r / 2), cx + r, cy + (r / 2), cx, cy + r, SHIELD_DARK)
    canvas.rrect(cx - r + 1, cy - r + 1, (2 * r) - 2, body_h - 1, [r / 2, 1].max, SHIELD_COLOR)
    canvas.tri(cx - r + 2, cy + (r / 2), cx + r - 2, cy + (r / 2), cx, cy + r - 1, SHIELD_COLOR)
    return if r < 4

    canvas.fill(cx - 1, cy - (r / 2), 2, r, SHIELD_LIGHT)
    canvas.fill(cx - (r / 2), cy - 1, r, 2, SHIELD_LIGHT)
  end

  def self.draw_speed_shape(canvas, cx, cy, r)
    canvas.tri(cx + (r / 2), cy - r, cx - r, cy + (r / 5), cx + (r / 6), cy + (r / 5), SPEED_DARK)
    canvas.tri(cx - (r / 2), cy + r, cx + r, cy - (r / 5), cx - (r / 6), cy - (r / 5), SPEED_DARK)
    canvas.tri(cx + (r / 2) - 1, cy - r + 1, cx - r + 2, cy + (r / 5) - 1, cx + (r / 6) - 1, cy + (r / 5) - 1,
               SPEED_COLOR)
    canvas.tri(cx - (r / 2) + 1, cy + r - 1, cx + r - 2, cy - (r / 5) + 1, cx - (r / 6) + 1, cy - (r / 5) + 1,
               SPEED_LIGHT)
  end

  def self.draw_boots_shape(canvas, cx, cy, r)
    shaft = [r, 2].max
    canvas.rrect(cx - (r / 2), cy - r, shaft, r + (r / 3), [r / 4, 1].max, BOOTS_COLOR)
    canvas.rrect(cx - (r / 2), cy + (r / 3), r + (r / 2), (2 * r) / 3, [r / 4, 1].max, BOOTS_COLOR)
    canvas.fill(cx - (r / 2), cy - r, shaft, [r / 3, 1].max, BOOTS_LIGHT)
    canvas.fill(cx + (r / 4), cy + ((2 * r) / 3), [r / 2, 1].max, 1, BOOTS_DARK)
    canvas.fill(cx - (r / 2), cy + (r / 2), [r / 3, 1].max, 1, BOOTS_DARK)
  end

  def self.draw_mouse(canvas, x, y, size, dir, squash)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      canvas.circle(cx, cy, [size / 3, 1].max, MOUSE_COLOR)
      return
    end
    r = [size / 4, 2].max
    side = dir == ByteYGame::LEFT ? 1 : -1
    ByteYBeasts.draw_side_tail(canvas, cx + (side * r), cy + (r / 2), side, r, MOUSE_DARK) if size >= 12
    draw_mouse_feet(canvas, cx, cy, r) if size >= 16
    draw_mouse_ears(canvas, cx, cy, size, r)
    if squash
      canvas.rrect(cx - r - 1, cy - r + 1, (2 * r) + 2, (2 * r) - 2, [r - 1, 1].max, MOUSE_COLOR)
    else
      canvas.circle(cx, cy, r, MOUSE_COLOR)
    end
    ByteYBeasts.draw_eyes(canvas, cx, cy - (r / 5), size, [r / 3, 2].max)
    canvas.fill(cx - 1, cy + (r / 4), 2, 1, MOUSE_DARK) if size >= 12
  end

  def self.draw_mouse_feet(canvas, cx, cy, r)
    foot = [r / 4, 1].max
    canvas.circle(cx - (r / 2), cy + r - 1, foot, MOUSE_DARK)
    canvas.circle(cx + (r / 2), cy + r - 1, foot, MOUSE_DARK)
  end

  def self.draw_mouse_ears(canvas, cx, cy, size, r)
    ear_r = [size / 10, 1].max
    ear_dx = [r - 1, 2].max
    ear_y = cy - (r / 2)
    canvas.circle(cx - ear_dx, ear_y, ear_r, MOUSE_COLOR)
    canvas.circle(cx + ear_dx, ear_y, ear_r, MOUSE_COLOR)
    return unless size >= 16

    inner = [ear_r / 2, 1].max
    canvas.circle(cx - ear_dx, ear_y, inner, MOUSE_LIGHT)
    canvas.circle(cx + ear_dx, ear_y, inner, MOUSE_LIGHT)
  end

  def self.draw_friend_ring(canvas, x, y, size)
    radius = [size / 4, 2].max
    canvas.rrect_line(x + 1, y + 1, size - 2, size - 2, radius, FRIEND_COLOR)
  end

  def self.draw_flash(canvas, x, y, size, color, phase)
    return if phase <= 0 || size < 8

    alpha = 230 - (phase * 55)
    ring = (color & 0xFFFFFF) | (alpha << 24)
    inset = 0
    inset = 3 if phase == 1
    inset = 1 if phase == 2
    radius = [size / 4, 3].max
    canvas.rrect_line(x + inset, y + inset, size - (2 * inset), size - (2 * inset), radius, ring)
  end

  def self.draw_landing(canvas, x, y, size, phase)
    return if phase <= 0 || size < 10

    cx = x + (size / 2)
    cy = y + (size / 2)
    alpha = 210 - (phase * 60)
    dust = (CRUMB_LIGHT & 0xFFFFFF) | (alpha << 24)
    spread = [size / 4, 2].max + phase
    puff = [size / 12, 1].max
    rise = (phase - 1)
    canvas.circle(cx - spread, cy + (size / 5) - rise, puff, dust)
    canvas.circle(cx + spread, cy + (size / 5) - rise, puff, dust)
    canvas.circle(cx - (spread / 2), cy + (size / 3) - rise, [puff - 1, 1].max, dust)
    canvas.circle(cx + (spread / 2), cy + (size / 3) - rise, [puff - 1, 1].max, dust)
  end
end

# Creature sprites for Byte-Y-Mice, using the shared palette in ByteYArt.
module ByteYBeasts
  include ByteYArt

  def self.creature_color(kind, scared)
    case kind
    when ByteYGame::CAT then scared ? SCARED_CAT_COLOR : CAT_COLOR
    when ByteYGame::DOG then DOG_COLOR
    when ByteYGame::SQUIRREL then SQUIRREL_COLOR
    when ByteYGame::SNAKE then SNAKE_COLOR
    when ByteYGame::HAWK then HAWK_COLOR
    else OWL_COLOR
    end
  end

  def self.draw_ghost(canvas, kind, scared, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    r = [size / 4, 1].max
    canvas.circle(cx, cy, r, 0x55303040)
    canvas.circle(cx, cy, [r / 2, 1].max, creature_color(kind, scared))
  end

  def self.draw_creature(canvas, kind, x, y, size, dir, scared, friendly)
    case kind
    when ByteYGame::CAT then draw_cat(canvas, x, y, size, dir, scared)
    when ByteYGame::DOG then draw_dog(canvas, x, y, size, dir)
    when ByteYGame::SQUIRREL then draw_squirrel(canvas, x, y, size, dir)
    when ByteYGame::SNAKE then draw_snake(canvas, x, y, size, dir)
    when ByteYGame::HAWK then draw_hawk(canvas, x, y, size)
    else draw_owl(canvas, x, y, size)
    end
    ByteYArt.draw_friend_ring(canvas, x, y, size) if friendly && size >= 10
  end

  def self.draw_tiny_creature(canvas, x, y, size, color)
    canvas.circle(x + (size / 2), y + (size / 2), [size / 3, 1].max, color)
  end

  def self.draw_cat(canvas, x, y, size, dir, scared)
    cx = x + (size / 2)
    cy = y + (size / 2)
    color = scared ? SCARED_CAT_COLOR : CAT_COLOR
    light = scared ? SCARED_CAT_LIGHT : CAT_LIGHT
    dark = scared ? SCARED_CAT_DARK : CAT_DARK
    if size < 8
      draw_tiny_creature(canvas, x, y, size, color)
      return
    end
    r = [size / 4, 2].max
    side = dir == ByteYGame::LEFT ? 1 : -1
    draw_side_tail(canvas, cx + (side * r), cy + (r / 2), side, r, dark) if size >= 12
    inner = size >= 16 ? light : color
    draw_cat_ears(canvas, cx, cy, r, color, inner)
    canvas.circle(cx, cy, r, color)
    if scared
      draw_wide_eyes(canvas, cx - (r / 2), cx + (r / 2), cy - (r / 5), [r / 2, 2].max)
    else
      ByteYBeasts.draw_eyes(canvas, cx, cy - (r / 5), size, [r / 3, 2].max)
    end
    canvas.fill(cx - 1, cy + (r / 4), 2, 1, dark) if size >= 12
    draw_whiskers(canvas, cx, cy + (r / 4), r, light) if size >= 20
  end

  def self.draw_cat_ears(canvas, cx, cy, r, color, light)
    ear_y = cy - (r / 2)
    canvas.tri(cx - r + 1, ear_y, cx - (r / 3), ear_y, cx - r + (r / 4) + 1, cy - r, color)
    canvas.tri(cx + r - 1, ear_y, cx + (r / 3), ear_y, cx + r - (r / 4) - 1, cy - r, color)
    canvas.tri(cx - r + 2, ear_y, cx - (r / 2), ear_y, cx - r + (r / 4) + 1, cy - r + 1, light)
    canvas.tri(cx + r - 2, ear_y, cx + (r / 2), ear_y, cx + r - (r / 4) - 1, cy - r + 1, light)
  end

  def self.draw_side_tail(canvas, start_x, start_y, side, r, color)
    mid_x = start_x + (side * ((r / 2) + 1))
    canvas.line(start_x, start_y, mid_x, start_y - (r / 4), color)
    canvas.line(mid_x, start_y - (r / 4), mid_x, start_y - (r / 2) - 1, color)
  end

  def self.draw_whiskers(canvas, cx, cy, r, color)
    canvas.line(cx - r + 2, cy, cx - r - 2, cy - (r / 6), color)
    canvas.line(cx + r - 2, cy, cx + r + 2, cy - (r / 6), color)
  end

  def self.draw_eyes(canvas, cx, cy, size, spread)
    eye = [size / 14, 1].max
    canvas.fill(cx - spread, cy, eye, eye, EYE_COLOR)
    canvas.fill(cx + spread - eye, cy, eye, eye, EYE_COLOR)
  end

  def self.draw_wide_eyes(canvas, left, right, cy, radius)
    canvas.circle(left, cy, radius, WHITE)
    canvas.circle(right, cy, radius, WHITE)
    pupil = [radius / 2, 1].max
    canvas.circle(left, cy, pupil, EYE_COLOR)
    canvas.circle(right, cy, pupil, EYE_COLOR)
  end

  def self.draw_dog(canvas, x, y, size, dir)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      draw_tiny_creature(canvas, x, y, size, DOG_COLOR)
      return
    end
    r = [size / 4, 2].max
    side = dir == ByteYGame::LEFT ? 1 : -1
    canvas.line(cx - (side * r), cy, cx - (side * (r + 2)), cy - (r / 2), DOG_DARK) if size >= 12
    ear = [r / 2, 2].max
    canvas.circle(cx - r + 1, cy - (r / 5), ear, DOG_DARK)
    canvas.circle(cx + r - 1, cy - (r / 5), ear, DOG_DARK)
    canvas.circle(cx, cy, r, DOG_COLOR)
    if size >= 12
      canvas.circle(cx, cy + (r / 3), [(r / 2) + 1, 2].max, DOG_LIGHT)
      canvas.fill(cx - 1, cy + (r / 2), 2, 2, EYE_COLOR)
    end
    draw_eyes(canvas, cx, cy - (r / 4), size, [r / 3, 2].max)
  end

  def self.draw_squirrel(canvas, x, y, size, dir)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      draw_tiny_creature(canvas, x, y, size, SQUIRREL_COLOR)
      return
    end
    r = [size / 5, 2].max
    side = dir == ByteYGame::LEFT ? 1 : -1
    body_x = cx - (side * (r / 3))
    draw_squirrel_tail(canvas, cx + (side * r), cy, r, side)
    canvas.tri(body_x - (r / 2), cy - (r / 2), body_x - (r / 4), cy - (r / 2), body_x - (r / 3), cy - r - 1,
               SQUIRREL_COLOR)
    canvas.tri(body_x + (r / 2), cy - (r / 2), body_x + (r / 4), cy - (r / 2), body_x + (r / 3), cy - r - 1,
               SQUIRREL_COLOR)
    canvas.circle(body_x, cy + (r / 5), [r - 1, 2].max, SQUIRREL_COLOR)
    canvas.circle(body_x, cy + (r / 3), [r / 3, 1].max, SQUIRREL_LIGHT) if size >= 16
    draw_eyes(canvas, body_x, cy, size, [r / 3, 2].max)
    canvas.fill(body_x - 1, cy + (r / 3), 2, 1, SQUIRREL_DARK) if size >= 12
  end

  def self.draw_squirrel_tail(canvas, tail_x, cy, r, side)
    tail_r = [r + (r / 3), 3].max
    canvas.circle(tail_x, cy - (r / 3), tail_r, SQUIRREL_DARK)
    canvas.circle(tail_x, cy - (r / 3), tail_r - 1, SQUIRREL_TAIL)
    canvas.circle(tail_x + side, cy - (r / 2), [tail_r / 2, 1].max, SQUIRREL_LIGHT)
  end

  def self.draw_snake(canvas, x, y, size, dir)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      draw_tiny_creature(canvas, x, y, size, SNAKE_COLOR)
      return
    end
    side = dir == ByteYGame::LEFT ? -1 : 1
    dx = [size / 3, 2].max
    amp = [size / 7, 1].max
    r = [size / 10, 1].max
    x0 = cx - (side * dx)
    x1 = cx - (side * (dx / 3))
    x2 = cx + (side * (dx / 2))
    x3 = cx + (side * dx)
    draw_snake_body(canvas, x0, cy, x1, cy - amp, x2, cy + amp, x3, cy, r)
    head_r = r + 1
    canvas.circle(x3, cy, head_r, SNAKE_COLOR)
    canvas.circle(x3, cy, [head_r - 1, 1].max, SNAKE_LIGHT) if size >= 12
    eye = [size / 14, 1].max
    canvas.fill(x3 + (side * (head_r / 2)) - (eye / 2), cy - (head_r / 2), eye, eye, EYE_COLOR)
    return unless size >= 18

    canvas.line(x3 + (side * head_r), cy, x3 + (side * (head_r + 3)), cy, TONGUE_COLOR)
  end

  def self.draw_snake_body(canvas, x0, y0, x1, y1, x2, y2, x_end, y_end, r)
    canvas.line(x0, y0, x1, y1, SNAKE_COLOR)
    canvas.line(x1, y1, x2, y2, SNAKE_COLOR)
    canvas.line(x2, y2, x_end, y_end, SNAKE_COLOR)
    canvas.circle(x0, y0, r, SNAKE_COLOR)
    canvas.circle(x1, y1, r, SNAKE_COLOR)
    canvas.circle(x2, y2, r, SNAKE_COLOR)
    canvas.circle(x1, y1, [r / 2, 1].max, SNAKE_LIGHT) if r >= 2
  end

  def self.draw_hawk(canvas, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      draw_tiny_creature(canvas, x, y, size, HAWK_COLOR)
      return
    end
    r = [size / 7, 2].max
    span = [(size * 2) / 5, 4].max
    draw_hawk_wing(canvas, cx, cy, span, -1, size)
    draw_hawk_wing(canvas, cx, cy, span, 1, size)
    canvas.circle(cx, cy, r, HAWK_DARK)
    canvas.circle(cx, cy - 1, r, HAWK_COLOR)
    head_r = [r - 1, 1].max
    head_y = cy - (r / 2) - 1
    canvas.circle(cx, head_y, head_r, HAWK_LIGHT)
    return unless size >= 14

    eye = [size / 16, 1].max
    eye_dx = [head_r / 2, 1].max
    canvas.fill(cx - eye_dx - 1, head_y - (eye / 2), eye, eye, EYE_COLOR)
    canvas.fill(cx + eye_dx, head_y - (eye / 2), eye, eye, EYE_COLOR)
    canvas.tri(cx - 2, head_y + head_r - 1, cx + 2, head_y + head_r - 1, cx, head_y + head_r + 3, BEAK_COLOR)
  end

  def self.draw_hawk_wing(canvas, cx, cy, span, side, size)
    tip_x = cx + (side * span)
    canvas.tri(cx, cy - 1, tip_x, cy - (size / 4), cx + (side * (span / 2)), cy + (size / 6), HAWK_DARK)
    canvas.tri(cx, cy - 1, tip_x - (side * 2), cy - (size / 5), cx + (side * (span / 2)), cy + (size / 12),
               HAWK_COLOR)
  end

  def self.draw_owl(canvas, x, y, size)
    cx = x + (size / 2)
    cy = y + (size / 2)
    if size < 8
      draw_tiny_creature(canvas, x, y, size, OWL_COLOR)
      return
    end
    r = [size / 4, 2].max
    draw_owl_tuft(canvas, cx - r + 1, cy - (r / 2), r, -1)
    draw_owl_tuft(canvas, cx + r - 1, cy - (r / 2), r, 1)
    canvas.circle(cx - (r - 2), cy + (r / 4), [r / 2, 2].max, OWL_DARK)
    canvas.circle(cx + (r - 2), cy + (r / 4), [r / 2, 2].max, OWL_DARK)
    canvas.circle(cx, cy, r, OWL_COLOR)
    canvas.circle(cx, cy + (r / 3), [r / 2, 1].max, OWL_LIGHT) if size >= 14
    draw_owl_eyes(canvas, cx, cy - (r / 5), r)
    return unless size >= 14

    beak_y = cy + (r / 6)
    canvas.tri(cx - 2, beak_y, cx + 2, beak_y, cx, beak_y + 3, BEAK_COLOR)
  end

  def self.draw_owl_tuft(canvas, base_x, base_y, r, side)
    width = [r / 2, 2].max
    canvas.tri(base_x, base_y, base_x - (side * width), base_y, base_x - side, base_y - (r + 1), OWL_DARK)
  end

  def self.draw_owl_eyes(canvas, cx, eye_y, r)
    eye_r = r >= 5 ? r / 2 : 1
    eye_dx = [r / 2, 2].max
    if eye_r >= 2
      canvas.circle(cx - eye_dx, eye_y, eye_r, WHITE)
      canvas.circle(cx + eye_dx, eye_y, eye_r, WHITE)
    end
    canvas.circle(cx - eye_dx, eye_y, [eye_r / 2, 1].max, EYE_COLOR)
    canvas.circle(cx + eye_dx, eye_y, [eye_r / 2, 1].max, EYE_COLOR)
  end
end

# Compact HUD chips and badges for Byte-Y-Mice, drawn with Theme surfaces and
# the same palette as the board sprites.
module ByteYHud
  def self.draw_chips(canvas, x, y, room, compact, game, cheese)
    h = compact ? 16 : 28
    pad = compact ? 4 : 7
    gap = compact ? 4 : 5
    full = !compact && room >= 330
    crumbs = game.crumbs_remaining - cheese
    x = draw_score_chip(canvas, x, y, h, pad, compact, game.score)
    x = draw_lives_chip(canvas, x + gap, y, h, pad, compact, full, game.lives)
    x = draw_crumb_chip(canvas, x + gap, y, h, pad, compact, full, crumbs)
    draw_cheese_chip(canvas, x + gap, y, h, pad, compact, full, cheese)
  end

  def self.chip_box(canvas, x, y, w, h, compact)
    radius = compact ? 4 : 7
    canvas.rrect(x, y, w, h, radius, Theme::FIELD)
    canvas.rrect_line(x, y, w, h, radius, compact ? Theme::BORDER : 0xFF303342)
  end

  def self.draw_score_chip(canvas, x, y, h, pad, compact, score)
    label = compact ? score.to_s : "Score #{score}"
    text_w = canvas.text_w(label, Gfx::SMALL)
    w = (pad * 2) + (compact ? 9 : 12) + text_w
    chip_box(canvas, x, y, w, h, compact)
    icon_r = compact ? 2 : 3
    canvas.circle(x + pad + icon_r, y + (h / 2), icon_r, Theme::ACCENT)
    canvas.text(x + pad + (compact ? 9 : 12), y + (compact ? 2 : 8), label, Theme::TEXT, Gfx::SMALL)
    x + w
  end

  def self.pips_width(lives, compact)
    return 0 if lives <= 0

    spacing = compact ? 5 : 8
    radius = compact ? 2 : 3
    ((lives - 1) * spacing) + (radius * 2)
  end

  def self.draw_lives_chip(canvas, x, y, h, pad, compact, full, lives)
    shown = lives > 5 ? 5 : lives
    label_w = full ? canvas.text_w('Lives', Gfx::SMALL) + 4 : 0
    w = (pad * 2) + label_w + pips_width(shown, compact)
    chip_box(canvas, x, y, w, h, compact)
    text_x = x + pad
    if full
      canvas.text(text_x, y + 8, 'Lives', Theme::TEXT, Gfx::SMALL)
      text_x += label_w
    end
    draw_pips(canvas, text_x, y + (h / 2), shown, compact)
    x + w
  end

  def self.draw_pips(canvas, x, cy, count, compact)
    spacing = compact ? 5 : 8
    radius = compact ? 2 : 3
    index = 0
    while index < count
      canvas.circle(x + radius + (index * spacing), cy, radius, ByteYArt::MOUSE_COLOR)
      index += 1
    end
  end

  def self.draw_crumb_chip(canvas, x, y, h, pad, compact, full, crumbs)
    label = full ? "Crumbs #{crumbs}" : crumbs.to_s
    text_w = canvas.text_w(label, Gfx::SMALL)
    icon_w = compact ? 7 : 10
    w = (pad * 2) + icon_w + text_w
    chip_box(canvas, x, y, w, h, compact)
    icon_x = x + pad + (compact ? 3 : 4)
    icon_cy = y + (h / 2)
    canvas.circle(icon_x, icon_cy, compact ? 2 : 3, ByteYArt::CRUMB_COLOR)
    canvas.fill(icon_x - 1, icon_cy - 1, 1, 1, ByteYArt::CRUMB_LIGHT)
    canvas.text(x + pad + icon_w, y + (compact ? 2 : 8), label, Theme::TEXT, Gfx::SMALL)
    x + w
  end

  def self.draw_cheese_chip(canvas, x, y, h, pad, compact, full, cheese)
    label = full ? "Cheese #{cheese}" : cheese.to_s
    text_w = canvas.text_w(label, Gfx::SMALL)
    icon_w = compact ? 8 : 11
    w = (pad * 2) + icon_w + text_w
    chip_box(canvas, x, y, w, h, compact)
    icon_cx = x + pad + (compact ? 4 : 5)
    icon_cy = y + (h / 2)
    draw_cheese_icon(canvas, icon_cx, icon_cy, compact ? 4 : 5)
    canvas.text(x + pad + icon_w, y + (compact ? 2 : 8), label, Theme::TEXT, Gfx::SMALL)
    x + w
  end

  def self.draw_cheese_icon(canvas, cx, cy, r)
    canvas.tri(cx - r, cy + (r / 2), cx + r, cy + (r / 2), cx, cy - r, ByteYArt::CHEESE_COLOR)
    canvas.fill(cx - 1, cy, 2, 1, ByteYArt::CHEESE_DARK) if r >= 5
  end

  def self.draw_power_badge(canvas, right, label, color)
    w = canvas.text_w(label, Gfx::SMALL) + 24
    x = right - w
    canvas.rrect(x, 37, w, 19, 9, Theme::FIELD)
    canvas.circle(x + 9, 46, 3, color)
    canvas.text(x + 15, 41, label, color, Gfx::SMALL)
    x - 5
  end
end

# The native RubyOS interface for Byte-Y-Mice. It owns one ByteYGame, queues
# key actions, pumps at most MAX_STEPS_PER_FRAME actions per frame (never in
# draw), and repaints only the cells that changed on the last tick.
require_relative '../lib/start_screen'

module ByteYStart
  include StartScreenHost

  def start_game(players)
    @mode = players == 2 ? ByteYMice::MODE_TWO_PLAYERS : ByteYMice::MODE_COMPUTER
    new_game
    @start.close
    invalidate
  end

  def draw_subtitle(canvas)
    right = draw_power_badges(canvas)
    line = "Byte-Y-Mice  •  Demo · seed #{format('%X', @seed)}"
    line = "#{line}  •  P#{@turn + 1}'s turn" if @mode == ByteYMice::MODE_TWO_PLAYERS
    line = "#{line}  •  Paused" unless @focused
    room = [right - margin - 8, 40].max
    color = @focused ? Theme::DIM : Theme::YELLOW
    UI.text_fit(canvas, margin, 44, line, room, color, Gfx::SMALL)
  end

  def draw_power_badges(canvas)
    right = width - margin
    if @game.boots_charges > 0
      right = ByteYHud.draw_power_badge(canvas, right, "Jump #{@game.boots_charges}", ByteYArt::BOOTS_COLOR)
    end
    if @game.speed_ticks > 0
      right = ByteYHud.draw_power_badge(canvas, right, "Speed #{@game.speed_ticks}", ByteYArt::SPEED_COLOR)
    end
    if @game.shield_ticks > 0
      right = ByteYHud.draw_power_badge(canvas, right, "Shield #{@game.shield_ticks}", ByteYArt::SHIELD_COLOR)
    end
    if @game.bite_back_ticks > 0
      right = ByteYHud.draw_power_badge(canvas, right, "Bite #{@game.bite_back_ticks}", ByteYArt::CAT_COLOR)
    end
    right
  end
end

class ByteYMice < App
  include ByteYStart

  MODE_COMPUTER = 1
  MODE_TWO_PLAYERS = 2
  WAIT_BUTTON = 0
  NEW_BUTTON = 1
  BUTTON_LABELS = ['Wait', 'New Game'].freeze
  BUTTON_WIDTHS = [62, 92].freeze
  BUTTON_H = 28
  BUTTON_GAP = 8
  MAX_QUEUE = 8
  MAX_STEPS_PER_FRAME = 2
  ANIM_TICKS = 10
  FX_TICKS = 24
  LAND_TICKS = 18

  attr_reader :game, :seed, :mode, :turn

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
    @anim_next = 0
    @fx_pos = -1
    @fx_start = 0
    @fx_color = 0
    @fx_shown = false
    @land_pos = -1
    @land_start = 0
    @land_shown = false
    @mode = MODE_COMPUTER
    @turn = 0
    @start = StartScreen.new(self, 'Maze-chase arcade game')
  end

  # ---- actions ----

  def new_game(seed = ByteYGame::DEFAULT_SEED)
    @seed = seed
    @turn = 0
    @game = ByteYGame.from_level(ByteYGame::DEMO_LEVEL, seed)
    @queue.clear
    @jump_armed = false
    @message = ''
    @redraw_all = true
    @dirty_cells.clear
    @dirty_mark.fill(false)
    reset_animations
    header_changed
  end

  def reset_animations
    @anim_next = 0
    @fx_pos = -1
    @land_pos = -1
    @fx_start = 0
    @land_start = 0
    @fx_shown = false
    @land_shown = false
  end

  def closed = reset_animations

  def queue_action(action)
    return if @start.open? || @game.over? || @queue.size >= MAX_QUEUE

    @queue << action
    if @mode == MODE_TWO_PLAYERS
      @turn = 1 - @turn
      header_changed
    end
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
    now = Port.ticks
    index = 0
    while index < @game.event_count
      event = @game.event_at(index)
      mark_dirty(event.pos) if event.pos >= 0
      trigger_event_fx(event, now)
      text = event_message(event)
      @message = text unless text.empty?
      index += 1
    end
  end

  def trigger_event_fx(event, now)
    case event.kind
    when :jumped
      @land_pos = event.pos
      @land_start = now
      @land_shown = true
      mark_dirty(event.pos)
    when :ate_crumb then start_flash(event.pos, ByteYArt::CRUMB_COLOR, now)
    when :ate_cheese then start_flash(event.pos, ByteYArt::CHEESE_LIGHT, now)
    when :got_speed then start_flash(event.pos, ByteYArt::SPEED_COLOR, now)
    when :got_boots then start_flash(event.pos, ByteYArt::BOOTS_COLOR, now)
    when :got_shield, :shield_absorbed then start_flash(event.pos, ByteYArt::SHIELD_COLOR, now)
    when :hit_by then start_flash(event.pos, 0xFFFF4D6D, now)
    when :bit_cat, :friend_nudge then start_flash(event.pos, ByteYArt::FRIEND_COLOR, now)
    end
  end

  def start_flash(pos, color, now)
    return if pos < 0

    @fx_pos = pos
    @fx_start = now
    @fx_color = color
    @fx_shown = true
    mark_dirty(pos)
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
    return if @start.open?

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
    update_animations
  end

  def update_animations
    now = Port.ticks
    return if now < @anim_next

    @anim_next = now + ANIM_TICKS
    dirty = false
    pos = 0
    while pos < ByteYGame::CELLS
      if @game.cell(pos) >= ByteYGame::CRUMB
        mark_dirty(pos)
        dirty = true
      end
      pos += 1
    end
    dirty = true if mark_effect_dirty(now)
    invalidate if dirty
  end

  def mark_effect_dirty(now)
    dirty = false
    fx = flash_active?(now)
    if fx || @fx_shown
      mark_dirty(@fx_pos) if @fx_pos >= 0
      @fx_shown = fx
      dirty = true
    end
    landing = landing_active?(now)
    if landing || @land_shown
      mark_dirty(@land_pos) if @land_pos >= 0
      @land_shown = landing
      dirty = true
    end
    dirty
  end

  def flash_active?(now)
    @fx_pos >= 0 && now >= @fx_start && (now - @fx_start) < FX_TICKS
  end

  def landing_active?(now)
    @land_pos >= 0 && now >= @land_start && (now - @land_start) < LAND_TICKS
  end

  def flash_phase(now)
    return 0 unless flash_active?(now)

    phase = (now - @fx_start) / (FX_TICKS / 3)
    phase > 2 ? 3 : phase + 1
  end

  def landing_phase(now)
    return 0 unless landing_active?(now)

    phase = (now - @land_start) / (LAND_TICKS / 3)
    phase > 2 ? 3 : phase + 1
  end

  def resized(_width, _height)
    @redraw_all = true
    invalidate
  end

  def key(event)
    return if start_key?(event)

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
    return if start_mouse?(event)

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
    return if start_draw?(canvas)

    @draw_now = Port.ticks
    @draw_phase = (@draw_now / ANIM_TICKS) & 7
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
    canvas.rrect(board_left - 3, board_top - 3, board_w + 6, board_h + 6, 6, 0xFF101119)
    canvas.rrect(board_left - 2, board_top - 2, board_w + 4, board_h + 4, 4, Theme::BORDER)
  end

  def draw_header(canvas)
    @header_stale = false
    canvas.fill(0, 0, width, header_h, Theme::PANEL)
    canvas.fill(0, 0, width, 2, Theme::ACCENT)
    canvas.fill(0, header_h - 1, width, 1, Theme::BORDER)
    if compact?
      ByteYHud.draw_chips(canvas, margin, 4, width - (2 * margin), true, @game, cheese_left)
      draw_footer(canvas)
      return
    end
    room = button_rect(WAIT_BUTTON)[0] - margin - 10
    ByteYHud.draw_chips(canvas, margin, 10, room, false, @game, cheese_left)
    draw_buttons(canvas) if show_buttons?
    draw_subtitle(canvas)
    draw_footer(canvas)
  end

  def cheese_left
    count = 0
    pos = 0
    while pos < ByteYGame::CELLS
      count += 1 if @game.cell(pos) == ByteYGame::CHEESE
      pos += 1
    end
    count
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
    color = status_color
    canvas.fill(0, top, width, footer_h, Theme::WINDOW)
    canvas.fill(0, top, width, 1, Theme::BORDER) unless compact?
    if compact?
      canvas.circle(margin + 2, top + 10, 2, color)
      UI.text_fit(canvas, margin + 8, top + 4, status_text, width - (2 * margin) - 8, color, Gfx::SMALL)
      return
    end
    canvas.circle(margin + 3, top + 14, 3, color)
    UI.text_fit(canvas, margin + 12, top + 6, status_text, width - (2 * margin) - 12, color, Gfx::UI)
    hint = 'Arrows/WASD move  •  Space jump  •  J + direction  •  . wait  •  N new game'
    UI.text_fit(canvas, margin, top + 26, hint, width - (2 * margin), Theme::DIM, Gfx::SMALL)
  end

  def status_text
    return 'Paused — window not focused. Click to continue.' unless @focused
    return status_body if @mode != MODE_TWO_PLAYERS

    "Player #{@turn + 1}  •  #{status_body}"
  end

  def status_body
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
      ByteYArt.draw_wall(canvas, x, y, size)
    else
      ByteYArt.draw_floor(canvas, x, y, size, pos)
      ByteYArt.draw_pickup(canvas, cell, x, y, size, @draw_phase, pos) if cell >= ByteYGame::CRUMB
    end
    draw_creatures(canvas, pos, x, y, size)
    ByteYArt.draw_mouse(canvas, x, y, size, @game.mouse_dir, landing_phase(@draw_now) == 1) if pos == @game.mouse
    draw_effects(canvas, pos, x, y, size)
  end

  def draw_creatures(canvas, pos, x, y, size)
    index = 0
    while index < @game.creature_count
      creature = @game.creature_at(index)
      if creature.pos == pos
        scared = creature.kind == ByteYGame::CAT && creature.scared > 0
        if !creature.alive || creature.respawn > 0
          ByteYBeasts.draw_ghost(canvas, creature.kind, scared, x, y, size)
        else
          ByteYBeasts.draw_creature(canvas, creature.kind, x, y, size, creature.dir, scared,
                                    @game.friendly?(creature))
        end
      end
      index += 1
    end
  end

  def draw_effects(canvas, pos, x, y, size)
    ByteYArt.draw_flash(canvas, x, y, size, @fx_color, flash_phase(@draw_now)) if pos == @fx_pos
    ByteYArt.draw_landing(canvas, x, y, size, landing_phase(@draw_now)) if pos == @land_pos
  end
end
