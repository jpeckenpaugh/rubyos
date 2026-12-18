# Tests of Byte-Y-Mice (apps/byte_y_mice.rb) on the host's Ruby:
#   ruby test/byte_y_mice_test.rb
# The rule tests mirror ldlt-bym 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

class App
  attr_accessor :window
  attr_reader :invalidates

  def initialize
    @invalidates = 0
  end

  def invalidate = @invalidates += 1
  def width = @window ? @window.cw : initial_size[0]
  def height = @window ? @window.ch : initial_size[1]
end

class Canvas
  attr_reader :w, :h, :px

  def initialize(w, h, color = 0)
    @w = w
    @h = h
    @px = Array.new(w * h, color)
  end
end

require_relative '../apps/byte_y_mice'

module Port
  class << self
    attr_accessor :ticks
  end
end

module ByteYTestSupport
  G = ByteYGame
  WALL_ROW = '###################'.freeze
  ISOLATED_CRUMB_ROW = '#.................#'.freeze

  def pos(row, col) = (row * G::COLS) + col

  # A 15x19 arena with one custom corridor and, optionally, an unreachable
  # pocket of crumbs so the level does not end by itself.
  def corridor(text, crumb_pocket: true)
    row = text.ljust(G::COLS, '#')[0, G::COLS]
    map = Array.new(G::ROWS, WALL_ROW)
    map[1] = row
    map[13] = ISOLATED_CRUMB_ROW if crumb_pocket
    map
  end

  def open_map
    map = Array.new(G::ROWS, WALL_ROW)
    map[1] = '#M................#'
    (2..13).each { |r| map[r] = "##{'.' * 17}#" }
    map[13] = '#.................#'
    map
  end

  def game_from(map, seed = 42)
    G.from_ascii(G::ROWS, G::COLS, map, seed)
  end

  def with_corridor(text, seed = 42, crumb_pocket: true)
    game_from(corridor(text, crumb_pocket: crumb_pocket), seed)
  end

  def narrow(text) = text.ljust(G::COLS, '#')

  def event_kinds(game)
    game.events.map(&:kind)
  end

  def snapshot(game)
    creatures = []
    i = 0
    while i < game.creature_count
      c = game.creature_at(i)
      creatures << [c.kind, c.pos, c.home, c.dir, c.scared, c.respawn, c.timer, c.alive]
      i += 1
    end
    cells = Array.new(G::CELLS) { |i| game.cell(i) }
    [game.tick_count, game.status, game.score, game.lives, game.crumbs_remaining,
     game.mouse, game.mouse_dir, game.mouse_home, game.last_action,
     game.bite_back_ticks, game.shield_ticks, game.speed_ticks,
     game.boots_charges, game.boots_cooldown, creatures, cells]
  end
end

class ByteYGameTest < Minitest::Test
  include ByteYTestSupport

  # ---- level / ASCII parsing ----

  def test_demo_level_loads_and_has_all_creatures
    game = G.new
    assert_equal G::PLAYING, game.status
    assert_equal 3, game.lives
    assert_equal 0, game.score
    assert_equal 0, game.tick_count
    assert_equal 135, game.crumbs_remaining
    assert_equal pos(1, 1), game.mouse
    assert_equal game.mouse, game.mouse_home
    assert_equal G::NONE, game.mouse_dir
    assert_equal G::WAIT_ACTION, game.last_action
    assert_equal 6, game.creature_count
    [G::CAT, G::DOG, G::SQUIRREL, G::SNAKE, G::HAWK, G::OWL].each do |kind|
      refute_nil game.find_creature(kind)
    end
    assert_equal 15, game.rows
    assert_equal 19, game.cols
  end

  def test_ascii_parser_maps_every_legend_character
    row1 = '#M.oC.S.D.V.N.H.QO#'
    row2 = "#..J.. ?#{'.' * 10}#"
    assert_equal 19, row1.length
    assert_equal 19, row2.length
    map = Array.new(15, WALL_ROW)
    map[1] = row1
    map[2] = row2
    game = game_from(map, 7)
    assert_parser_cells(game)
    assert_parser_creatures(game)
  end

  def assert_parser_cells(game)
    assert_equal G::WALL, game.cell(pos(1, 0))
    assert_equal G::EMPTY, game.cell(pos(1, 1))
    assert_equal G::CRUMB, game.cell(pos(1, 2))
    assert_equal G::CHEESE, game.cell(pos(1, 3))
    assert_equal G::SHIELD, game.cell(pos(1, 6))
    assert_equal G::SPEED, game.cell(pos(1, 10))
    assert_equal G::BOOTS, game.cell(pos(2, 3))
    assert_equal G::EMPTY, game.cell(pos(1, 4))
    assert_equal G::EMPTY, game.cell(pos(2, 7)) # '?'
    assert_equal G::EMPTY, game.cell(pos(2, 6)) # space
    assert_equal 22, game.crumbs_remaining # row 1 has 7 crumbs + 1 cheese; row 2 has 14 crumbs
    assert_equal pos(1, 1), game.mouse
  end

  def assert_parser_creatures(game)
    expected = [
      [G::CAT, pos(1, 4), G::LEFT], [G::DOG, pos(1, 8), G::RIGHT],
      [G::SQUIRREL, pos(1, 16), G::UP], [G::SNAKE, pos(1, 12), G::RIGHT],
      [G::HAWK, pos(1, 14), G::LEFT], [G::OWL, pos(1, 17), G::DOWN]
    ]
    expected.each do |kind, creature_pos, dir|
      creature = game.find_creature(kind)
      assert_equal kind, creature.kind
      assert_equal creature_pos, creature.pos
      assert_equal dir, creature.dir
      assert_equal creature_pos, creature.home
    end
  end

  def test_ascii_parser_rejects_wrong_dimensions_and_caps_creatures
    assert_raises(ArgumentError) { G.from_ascii(14, 19, Array.new(14, WALL_ROW), 1) }
    assert_raises(ArgumentError) { G.from_ascii(15, 18, Array.new(15, WALL_ROW), 1) }
    assert_raises(ArgumentError) { G.from_ascii(15, 19, Array.new(14, WALL_ROW), 1) }
    bad_width = Array.new(15, WALL_ROW)
    bad_width[1] = "#M#{'#' * 16}"
    assert_raises(ArgumentError) { G.from_ascii(15, 19, bad_width, 1) }

    full = Array.new(15, WALL_ROW)
    full[1] = '#MCCCCCCCCCCCCCCCC#'
    capped = game_from(full)
    assert_equal G::MAX_CREATURES, capped.creature_count
  end

  # ---- deterministic seeds / initial state ----

  def test_seeded_rng_matches_reference_lcg_and_seeds_do_not_change_rules
    game = G.from_ascii(G::ROWS, G::COLS, G::DEMO_LEVEL.map, 42)
    assert_equal 42, game.rng_state
    assert_equal 0x4099B181, game.rng_next_u32
    assert_equal 0x168F5CEC, game.rng_next_u32
    assert_equal 0x93C8B35B, game.rng_next_u32

    zero = G.from_ascii(G::ROWS, G::COLS, G::DEMO_LEVEL.map, 0)
    assert_equal 0x1BAD5EED, zero.rng_state
    assert_equal 0xFD343368, zero.rng_next_u32
    assert_equal 0xE9B8FFA7, zero.rng_next_u32

    a = G.new
    b = G.new
    assert_equal 0xC0FFEE, a.rng_state
    assert_equal snapshot(a), snapshot(b)
    other_seed = G.from_ascii(G::ROWS, G::COLS, G::DEMO_LEVEL.map, 999)
    assert_equal snapshot(a), snapshot(other_seed)
    assert_equal 0x2A72C675, a.rng_next_u32
    assert_equal 0x80C2A550, a.rng_next_u32
  end

  def test_same_seed_and_actions_are_deterministic
    script = [G.move_action(G::RIGHT), G.move_action(G::RIGHT), G.move_action(G::DOWN),
              G.move_action(G::LEFT), G.wait_action, G.move_action(G::UP)]
    g1 = G.new
    g2 = G.new
    script.each do |action|
      g1.step(action)
      g2.step(action)
      assert_equal snapshot(g1), snapshot(g2)
      assert_equal event_kinds(g1), event_kinds(g2)
    end
    assert_equal 6, g1.tick_count
    assert_equal g1.score, g2.score
    assert_equal g1.mouse, g2.mouse
  end

  # ---- movement / jump / wait ----

  def test_move_wait_blocked_and_none_actions
    game = with_corridor('#M #')
    game.step(G.move_action(G::RIGHT))
    assert_equal pos(1, 2), game.mouse
    assert_equal G::RIGHT, game.mouse_dir
    assert_equal [:moved], event_kinds(game)
    assert_equal 1, game.tick_count

    game.step(G.move_action(G::RIGHT))
    assert_equal pos(1, 2), game.mouse
    assert_equal [:blocked], event_kinds(game)
    assert_equal 2, game.tick_count
  end

  def test_wall_blocked_and_wait
    game = with_corridor('#M#')
    game.step(G.move_action(G::RIGHT))
    assert_equal pos(1, 1), game.mouse
    assert_equal G::RIGHT, game.mouse_dir
    assert_equal [:blocked], event_kinds(game)
    assert_equal 1, game.tick_count

    game.step(G.wait_action)
    assert_equal pos(1, 1), game.mouse
    assert_equal [], event_kinds(game)
    assert_equal 2, game.tick_count
    assert game.last_action.wait?

    game.step(G.move_action(G::NONE))
    assert_equal pos(1, 1), game.mouse
    assert_equal [], event_kinds(game)
    assert_equal 3, game.tick_count
  end

  def test_jump_requires_boots_and_respects_charges_and_cooldown
    game = with_corridor('#MJ#..')
    game.step(G.jump_action(G::RIGHT))
    assert_equal [:blocked], event_kinds(game)
    assert_equal pos(1, 1), game.mouse

    game.step(G.move_action(G::RIGHT)) # pick up boots at col 2
    assert_equal pos(1, 2), game.mouse
    assert_equal 2, game.boots_charges
    assert_equal 0, game.boots_cooldown
    assert_includes event_kinds(game), :got_boots

    game.step(G.jump_action(G::RIGHT)) # wall at col 3, lands col 4
    assert_equal pos(1, 4), game.mouse
    assert_equal 1, game.boots_charges
    assert_equal 9, game.boots_cooldown # set to 10 then ticked down
    assert_equal %i[jumped ate_crumb], event_kinds(game)

    game.step(G.jump_action(G::RIGHT)) # cooldown blocks
    assert_equal pos(1, 4), game.mouse
    assert_equal [:blocked], event_kinds(game)
    assert_equal 8, game.boots_cooldown

    game.step(G.jump_action(G::NONE))
    assert_equal [:blocked], event_kinds(game)
    assert_equal 7, game.boots_cooldown

    7.times { game.step(G.wait_action) }
    assert_equal 0, game.boots_cooldown
    game.step(G.jump_action(G::LEFT)) # lands col 2 over col 3 wall
    assert_equal pos(1, 2), game.mouse
    assert_equal 0, game.boots_charges
  end

  def test_crumb_scores_clears_cell_and_wins
    map = Array.new(15, WALL_ROW)
    map[1] = narrow('#M.')
    game = game_from(map)
    assert_equal 1, game.crumbs_remaining
    game.step(G.move_action(G::RIGHT))
    assert_equal 10, game.score
    assert_equal 0, game.crumbs_remaining
    assert_equal G::EMPTY, game.cell(pos(1, 2))
    assert_equal %i[moved ate_crumb level_cleared], event_kinds(game)
    crumb_event = game.events[1]
    assert_equal pos(1, 2), crumb_event.pos
    assert_equal 10, crumb_event.score
    assert_equal G::WON, game.status
    assert_equal 'won', game.status_name

    before = snapshot(game)
    game.step(G.move_action(G::RIGHT))
    assert_equal before, snapshot(game)
    assert_equal [], event_kinds(game)
  end

  def test_speed_boost_gives_extra_step_and_ticks_down
    game = with_corridor('#MV....')
    # Picking up speed at col 2 also takes the extra step in the same action.
    game.step(G.move_action(G::RIGHT))
    assert_equal pos(1, 3), game.mouse
    assert_equal 34, game.speed_ticks
    assert_equal 10, game.score
    assert_includes event_kinds(game), :got_speed
    game.step(G.move_action(G::RIGHT))
    assert_equal pos(1, 5), game.mouse
    assert_equal %i[moved ate_crumb moved ate_crumb], event_kinds(game)
    assert_equal 33, game.speed_ticks
    assert_equal 30, game.score
  end

  # ---- creatures / contact / power-ups ----

  def test_cheese_scares_cat_and_allows_bite_then_respawn
    game = with_corridor('#M.oC', crumb_pocket: true)
    game.step(G.move_action(G::RIGHT))
    game.step(G.move_action(G::RIGHT)) # onto cheese at col 3; cat at col 4
    assert_equal 260, game.score
    assert_equal 39, game.bite_back_ticks
    assert_includes event_kinds(game), :ate_cheese
    assert_includes event_kinds(game), :bit_cat
    cat = game.find_creature(G::CAT)
    assert_equal 19, cat.respawn
    assert_equal 0, cat.scared
    assert_equal cat.home, cat.pos
    assert_equal G::UP, cat.dir
    assert_equal 3, game.lives
    assert_equal G::PLAYING, game.status

    # respawn counts down while the cat is inactive, then returns home
    18.times { game.step(G.wait_action) }
    assert_equal 1, cat.respawn
    game.step(G.wait_action)
    assert_equal 0, cat.respawn
    assert_equal cat.home, cat.pos
    assert_equal 0, cat.scared
  end

  def test_cheese_timer_and_powerup_timers_tick_down
    game = with_corridor('#M.o')
    game.step(G.move_action(G::RIGHT))
    game.step(G.move_action(G::RIGHT))
    assert_equal 39, game.bite_back_ticks
    assert_equal 60, game.score
    39.times { game.step(G.wait_action) }
    assert_equal 0, game.bite_back_ticks
    assert_equal G::PLAYING, game.status

    shield_game = with_corridor('#MS...')
    shield_game.step(G.move_action(G::RIGHT))
    assert_equal 49, shield_game.shield_ticks
    assert_includes event_kinds(shield_game), :got_shield
    49.times { shield_game.step(G.wait_action) }
    assert_equal 0, shield_game.shield_ticks
  end

  def test_shield_absorbs_one_cat_hit_without_losing_a_life
    game = with_corridor('#MS.C')
    game.step(G.move_action(G::RIGHT)) # pick up shield at col 2
    assert_equal 49, game.shield_ticks
    assert_equal 3, game.lives
    game.step(G.move_action(G::RIGHT)) # step into the cat at col 3
    assert_equal 3, game.lives
    assert_equal 0, game.shield_ticks
    assert_includes event_kinds(game), :shield_absorbed
    refute_includes event_kinds(game), :hit_by
  end

  def test_cat_contact_in_corridor_loses_a_life
    game = with_corridor('#M.C')
    game.step(G.move_action(G::RIGHT)) # eats crumb at col 2, then cat moves onto mouse
    assert_equal 2, game.lives
    assert_includes event_kinds(game), :hit_by
    assert_equal pos(1, 1), game.mouse
  end

  def test_cat_hit_loses_life_and_resets
    # A reachable crumb keeps eating at col 2 from ending the level.
    map = ['###################', '#M.C..............#'] + Array.new(12, WALL_ROW) + ['###################']
    game = game_from(map)
    game.step(G.move_action(G::RIGHT))
    assert_equal 2, game.lives
    assert_includes event_kinds(game), :hit_by
    assert_includes event_kinds(game), :life_lost
    assert_equal pos(1, 1), game.mouse
    cat = game.find_creature(G::CAT)
    assert_equal cat.home, cat.pos
    assert_equal G::PLAYING, game.status
  end

  def test_cat_kills_game_over_at_zero_lives_and_ignores_actions
    map = ['###################', '#M.C..............#'] + Array.new(12, WALL_ROW) + ['###################']
    game = game_from(map)
    3.times { game.step(G.move_action(G::RIGHT)) }
    assert_equal 0, game.lives
    assert_equal G::GAME_OVER, game.status
    assert_equal 'game_over', game.status_name
    assert_includes event_kinds(game), :hit_by
    assert_includes event_kinds(game), :game_over
    before = snapshot(game)
    game.step(G.move_action(G::LEFT))
    assert_equal before, snapshot(game)
    assert_equal [], event_kinds(game)
  end

  def test_dog_chases_hostile_and_holds_position_when_shield_active
    hostile = with_corridor('#M...D')
    dog0 = hostile.find_creature(G::DOG).pos
    hostile.step(G.wait_action)
    dog1 = hostile.find_creature(G::DOG).pos
    assert_operator dog1, :<, dog0
    refute hostile.friendly?(hostile.find_creature(G::DOG))

    friendly = with_corridor('#MS.D')
    friendly.step(G.move_action(G::RIGHT)) # picks up shield; dog stays put
    assert_operator friendly.shield_ticks, :>, 0
    dog_before = friendly.find_creature(G::DOG).pos
    friendly.step(G.wait_action)
    assert_equal dog_before, friendly.find_creature(G::DOG).pos
    assert friendly.friendly?(friendly.find_creature(G::DOG))

    # Walk into the friendly dog: nudge, no harm.
    lives = friendly.lives
    friendly.step(G.move_action(G::RIGHT))
    friendly.step(G.move_action(G::RIGHT))
    assert_equal lives, friendly.lives
    assert_includes event_kinds(friendly), :friend_nudge
  end

  def test_owl_quiet_friendliness_and_hostility
    game = with_corridor('#MO')
    owl = game.find_creature(G::OWL)
    assert game.friendly?(owl) # initial last action is Wait
    game.step(G.wait_action)
    assert game.friendly?(owl)
    game.step(G.wait_action)
    assert_equal 3, game.lives
    refute_includes event_kinds(game), :hit_by

    moving = with_corridor('#M....O')
    moving.step(G.wait_action)
    assert moving.friendly?(moving.find_creature(G::OWL))
    moving.step(G.move_action(G::RIGHT))
    refute moving.friendly?(moving.find_creature(G::OWL))
  end

  def test_snake_moves_every_other_tick_and_hurts_on_contact
    game = with_corridor('#M..N......')
    snake = game.find_creature(G::SNAKE)
    start = snake.pos
    game.step(G.wait_action)
    assert_equal start, snake.pos
    assert_equal 1, snake.timer
    game.step(G.wait_action)
    refute_equal start, snake.pos
    assert_equal 0, snake.timer

    dangerous = with_corridor('#NM.')
    lives = dangerous.lives
    2.times { dangerous.step(G.wait_action) }
    assert_equal lives - 1, dangerous.lives
    assert_includes event_kinds(dangerous), :hit_by
  end

  def test_hawk_swoops_two_cells_when_aligned
    game = with_corridor('#M......H')
    hawk = game.find_creature(G::HAWK)
    start = hawk.pos
    game.step(G.wait_action)
    assert_operator hawk.pos, :<, start
    assert_equal start - 2, hawk.pos
  end

  def test_squirrel_moves_every_other_tick_and_relocates_a_crumb
    map = corridor('#M...Q.', crumb_pocket: false)
    map[13] = WALL_ROW
    game = game_from(map)
    crumbs = game.crumbs_remaining
    assert_equal 4, crumbs
    squirrel = game.find_creature(G::SQUIRREL)
    start = squirrel.pos
    game.step(G.wait_action)
    assert_equal start, squirrel.pos
    game.step(G.wait_action)
    assert_equal pos(1, 4), squirrel.pos
    assert_equal crumbs, game.crumbs_remaining
    assert_equal G::CRUMB, game.cell(pos(1, 5))
    assert_equal G::EMPTY, game.cell(pos(1, 4))
    assert_equal G::PLAYING, game.status
  end

  def test_event_log_keeps_sixteen_events_and_drops_the_rest
    game = G.new
    17.times { |i| game.push_event(:blocked, i) }
    assert_equal 16, game.event_count
    assert_equal 15, game.event_at(15).pos
    assert_equal 16, game.events.size
  end

  def test_boots_pickup_stacks_and_saturating_helpers
    game = with_corridor('#MJ#..', crumb_pocket: true)
    game.step(G.move_action(G::RIGHT))
    assert_equal 2, game.boots_charges
    assert_equal G::EMPTY, game.cell(pos(1, 2))
    assert_equal 65_535, game.sat_add_u16(65_535, 10)
    assert_equal 255, game.sat_add_u8(255, 2)
  end

  # ---- reset ----

  def test_reset_restores_demo_level_and_default_seed
    game = with_corridor('#M.C', 123)
    game.step(G.move_action(G::RIGHT))
    game.reset
    fresh = G.new
    assert_equal snapshot(fresh), snapshot(game)
    assert_equal 0xC0FFEE, game.rng_state
  end

  def test_reset_with_seed_restores_custom_level
    map = Array.new(15, WALL_ROW)
    map[1] = narrow('#M.oC.')
    custom = ByteYLevel.new(15, 19, map)
    game = G.new
    game.reset_with_seed(custom, 42)
    assert_equal 42, game.rng_state
    assert_equal G::CHEESE, game.cell(pos(1, 3))
    assert_equal pos(1, 1), game.mouse
    assert_equal 3, game.crumbs_remaining
    assert_equal 1, game.creature_count
    assert_equal G::CAT, game.find_creature(G::CAT).kind
  end
end

class ByteYAppTest < Minitest::Test
  include ByteYTestSupport

  KeyStub = Struct.new(:name, :char, :shift)
  MouseStub = Struct.new(:kind, :x, :y, :button)

  # Minimal window/desktop stubs for app wiring and draw smoke tests.
  class FakeWindow
    attr_accessor :cw, :ch

    def initialize(width = 620, height = 560)
      @cw = width
      @ch = height
    end
  end

  class FakeCanvas
    attr_reader :calls

    def initialize
      @calls = 0
    end

    def clear(_color) = @calls += 1
    def fill(_x, _y, _w, _h, _c) = @calls += 1
    def rrect(_x, _y, _w, _h, _r, _c) = @calls += 1
    def rrect_line(_x, _y, _w, _h, _r, _c) = @calls += 1
    def scale(*_args) = @calls += 1

    def line(_x0, _y0, _x1, _y1, _c) = @calls += 1

    def button(*, **)
      @calls += 1
    end

    def circle(_cx, _cy, _radius, _color) = @calls += 1
    def tri(_x0, _y0, _x1, _y1, _x2, _y2, _color) = @calls += 1
    def text(_x, _y, _text, _color, _font = 0) = @calls += 1
    def text_center(_x, _y, _w, _h, _text, _color, _font = 0) = @calls += 1

    def text_w(text, _font = 0) = text.to_s.length * 7
  end

  module FakeRubyOS
    class FakeWM
      attr_accessor :focused
    end

    def self.wm
      @wm ||= FakeWM.new
    end
  end

  # The app calls RubyOS.wm.focused in tick; keep the stub local to the test.
  def app_with_window(width = 620, height = 560)
    app = ByteYMice.new
    app.start_game(1)
    win = FakeWindow.new(width, height)
    app.window = win
    app
  end

  def setup
    Object.const_set(:RubyOS, FakeRubyOS) unless defined?(RubyOS)
    Port.ticks = 0
    unless defined?(Theme)
      Object.const_set(:Theme, Module.new)
      Theme.const_set(:WINDOW, 1)
      Theme.const_set(:PANEL, 2)
      Theme.const_set(:FIELD, 3)
      Theme.const_set(:BORDER, 4)
      Theme.const_set(:TEXT, 5)
      Theme.const_set(:DIM, 6)
      Theme.const_set(:FAINT, 7)
      Theme.const_set(:ACCENT, 8)
      Theme.const_set(:ACCENT2, 9)
      Theme.const_set(:BLUE, 10)
      Theme.const_set(:GREEN, 11)
      Theme.const_set(:YELLOW, 12)
      Theme.const_set(:ORANGE, 13)
      Theme.const_set(:SELECTION, 14)
    end
    unless defined?(Gfx)
      Object.const_set(:Gfx, Module.new)
      Gfx.const_set(:UI, 0)
      Gfx.const_set(:BOLD, 1)
      Gfx.const_set(:MONO, 2)
      Gfx.const_set(:SMALL, 3)
      Gfx.const_set(:TITLE, 4)
      Gfx.const_set(:HUGE, 5)
    end
    unless defined?(UI)
      Object.const_set(:UI, Module.new)
      UI.const_set(:FOCUS, 10)
      UI.module_eval do
        def self.inside?(rect, x, y)
          x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
        end

        def self.text_fit(canvas, _x, _y, text, _room, _color, _font = 0)
          canvas.text(0, 0, text, 0)
        end

        def self.focus_ring(canvas, x, y, w, h, r)
          canvas.rrect_line(x, y, w, h, r, 10)
        end
      end
    end
    RubyOS.wm.focused = nil
  end

  def test_keys_queue_and_tick_pumps_bounded_steps
    app = app_with_window
    win = app.window
    RubyOS.wm.focused = win
    app.key(KeyStub.new('right', '', false))
    app.key(KeyStub.new('.', '.', false))
    assert_equal 0, app.game.tick_count
    app.tick
    assert_equal 2, app.game.tick_count
    assert_equal pos(1, 2), app.game.mouse
    assert_equal 10, app.game.score

    # Three queued waits drain two per frame, then one.
    app.key(KeyStub.new('.', '.', false))
    app.key(KeyStub.new('.', '.', false))
    app.key(KeyStub.new('.', '.', false))
    app.tick
    assert_equal 4, app.game.tick_count
    app.tick
    assert_equal 5, app.game.tick_count
  end

  def test_jump_and_wait_keys
    app = app_with_window
    win = app.window
    RubyOS.wm.focused = win
    app.key(KeyStub.new('j', 'j', false))
    app.key(KeyStub.new('right', 'd', false))
    app.tick
    assert_equal ByteYAction::JUMP, app.game.last_action.kind
    assert_equal G::RIGHT, app.game.last_action.dir
    assert_equal 1, app.game.tick_count

    app.key(KeyStub.new('space', ' ', false)) # jumps facing right
    app.tick
    assert_equal ByteYAction::JUMP, app.game.last_action.kind
    assert_equal G::RIGHT, app.game.last_action.dir

    app.key(KeyStub.new('w', 'w', false))
    app.tick
    assert_equal ByteYAction::MOVE, app.game.last_action.kind
    assert_equal G::UP, app.game.last_action.dir

    app.key(KeyStub.new('.', '.', false))
    app.tick
    assert app.game.last_action.wait?
  end

  def test_focus_pause_and_new_game
    app = app_with_window
    win = app.window
    RubyOS.wm.focused = win
    app.key(KeyStub.new('right', '', false))
    app.tick
    ticks = app.game.tick_count
    RubyOS.wm.focused = Object.new
    app.key(KeyStub.new('right', '', false))
    app.tick
    app.tick
    assert_equal ticks, app.game.tick_count

    RubyOS.wm.focused = win
    app.tick
    assert_equal ticks + 1, app.game.tick_count

    app.key(KeyStub.new('n', 'n', false))
    assert_equal 0, app.game.tick_count
    assert_equal 0, app.game.score
    assert_equal G::PLAYING, app.game.status
  end

  def test_buttons_hover_leave_and_new_game_seed
    app = app_with_window
    RubyOS.wm.focused = app.window
    new_rect = app.button_rect(ByteYMice::NEW_BUTTON)
    x = new_rect[0] + 2
    y = new_rect[1] + 2
    app.mouse(MouseStub.new('move', x, y, 0))
    assert_equal ByteYMice::NEW_BUTTON, app.instance_variable_get(:@hot_button)
    app.mouse(MouseStub.new('move', -1, -1, 0))
    assert_equal(-1, app.instance_variable_get(:@hot_button))
    app.mouse(MouseStub.new('down', x, y, 1))
    assert_equal 0, app.game.tick_count
    app.new_game(42)
    assert_equal 42, app.seed
    assert_equal 42, app.game.rng_state
  end

  def test_draw_smoke_at_full_and_minimum_sizes
    app = app_with_window(620, 560)
    RubyOS.wm.focused = app.window
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert_operator canvas.calls, :>, 285
    app.window.cw = 200
    app.window.ch = 120
    app.resized(200, 120)
    small = FakeCanvas.new
    app.draw(small)
    assert_operator small.calls, :>, 285
    app.key(KeyStub.new('right', '', false))
    app.tick
    before = canvas.calls
    app.draw(canvas)
    assert_operator canvas.calls, :>, before # incremental redraw after an action
  end

  def test_animation_cadence_and_focus_pause
    app = app_with_window
    win = app.window
    RubyOS.wm.focused = win
    Port.ticks = 100
    app.key(KeyStub.new('.', '.', false))
    app.tick
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert_empty app.instance_variable_get(:@dirty_cells)

    Port.ticks = 105
    app.tick
    assert_empty app.instance_variable_get(:@dirty_cells)
    Port.ticks = 110
    app.tick
    refute_empty app.instance_variable_get(:@dirty_cells)
    app.draw(canvas)

    RubyOS.wm.focused = Object.new
    Port.ticks = 200
    app.tick
    assert_empty app.instance_variable_get(:@dirty_cells)
  end

  def test_pickup_flash_triggers_and_expires
    app = app_with_window
    RubyOS.wm.focused = app.window
    Port.ticks = 50
    app.key(KeyStub.new('right', '', false))
    app.tick
    assert_equal pos(1, 2), app.instance_variable_get(:@fx_pos)
    assert app.flash_active?(50)
    assert_equal 1, app.flash_phase(50)
    refute app.flash_active?(50 + ByteYMice::FX_TICKS)

    app.new_game
    assert_equal(-1, app.instance_variable_get(:@fx_pos))
    assert_equal(-1, app.instance_variable_get(:@land_pos))
    assert_equal false, app.instance_variable_get(:@fx_shown)
    assert_equal false, app.instance_variable_get(:@land_shown)
  end

  def test_closed_cancels_transient_animation_state
    app = app_with_window
    app.instance_variable_set(:@fx_pos, pos(1, 2))
    app.instance_variable_set(:@fx_start, 70)
    app.instance_variable_set(:@fx_shown, true)
    app.instance_variable_set(:@land_pos, pos(1, 1))
    app.instance_variable_set(:@land_start, 70)
    app.instance_variable_set(:@land_shown, true)
    assert app.flash_active?(70)
    assert app.landing_active?(70)
    app.closed
    assert_equal(-1, app.instance_variable_get(:@fx_pos))
    assert_equal(-1, app.instance_variable_get(:@land_pos))
    refute app.flash_active?(70)
    refute app.landing_active?(70)
  end

  def test_effects_draw_without_error_and_clear
    app = app_with_window(620, 560)
    RubyOS.wm.focused = app.window
    Port.ticks = 20
    app.key(KeyStub.new('right', '', false))
    app.tick
    assert app.flash_active?(20)
    canvas = FakeCanvas.new
    app.draw(canvas)
    assert_operator canvas.calls, :>, 285
    Port.ticks = 20 + ByteYMice::FX_TICKS
    app.tick
    refute app.flash_active?(Port.ticks)
    app.draw(canvas)
    assert_empty app.instance_variable_get(:@dirty_cells)
  end

  def test_app_opens_single_player_start_screen
    app = ByteYMice.new
    win = FakeWindow.new
    app.window = win
    RubyOS.wm.focused = win
    assert app.start_open?
    assert_equal 1, app.instance_variable_get(:@start).button_count
    app.draw(FakeCanvas.new)
    app.key(KeyStub.new('2', '2', false))
    assert app.start_open?
    app.key(KeyStub.new('enter', '', false))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    app.key(KeyStub.new('right', '', false))
    app.tick
    assert_equal 1, app.game.tick_count
  end
end
