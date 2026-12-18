# Tests of Color Cube (apps/color_cube.rb) on the host's Ruby:
#   ruby test/color_cube_test.rb
# The rule tests mirror ldlt-color-cube 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

class App
  attr_accessor :window

  def initialize
    @window = nil
  end

  def invalidate = nil
  def width = @window ? @window.cw : 640
  def height = @window ? @window.ch : 560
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
  BLUE = 0xFF4C9AFF
  GREEN = 0xFF3DD68C
  YELLOW = 0xFFFFC145
  ORANGE = 0xFFFF8A3D

  def self.accent = ACCENT
end

module Gfx
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4
  HUGE = 5

  def self.mix256(from, to, weight) = (from + to + weight) & 0xFFFFFF
  def self.alpha(color, alpha) = (color & 0xFFFFFF) | (alpha << 24)
end

module UI
  FOCUS = Theme::BLUE

  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end

  def self.mono_w = 8
  def self.focus_ring(canvas, x, y, w, h, radius) = canvas.rrect_line(x - 2, y - 2, w + 4, h + 4, radius + 2, FOCUS)
  def self.ellipsis(_canvas, text, _room, _font = Gfx::UI) = text

  def self.text_fit(canvas, x, y, text, _room, color, font = Gfx::UI)
    canvas.text(x, y, text, color, font)
  end

  def self.wrap(text, columns)
    lines = []
    current = +''
    text.split.each do |word|
      if !current.empty? && current.length + 1 + word.length > columns
        lines << current
        current = +word
      else
        current << ' ' unless current.empty?
        current << word
      end
    end
    lines << current unless current.empty?
    lines.empty? ? [''] : lines
  end
end

# Records drawing calls, so a draw covers every branch without a framebuffer.
class Canvas
  attr_reader :calls, :w, :h, :px

  def initialize(w = 0, h = 0, color = 0)
    @calls = 0
    @w = w
    @h = h
    @px = Array.new(w * h, color)
  end

  def clear(_color) = @calls += 1
  def fill(*_args) = @calls += 1
  def rrect(*_args) = @calls += 1
  def rrect_line(*_args) = @calls += 1
  def button(*_args, **_kwargs) = @calls += 1
  def scale(*_args) = @calls += 1
  def clip(*_args) = @calls += 1
  def noclip = @calls += 1
  def text_center(*_args) = @calls += 1

  def text(x, _y, string, _color, _font = Gfx::UI)
    (@calls += 1
     x + (string.length * 7))
  end

  def text_w(string, _font = Gfx::UI) = string.length * 7
  def font_h(_font = Gfx::UI) = 17
end

module Port
  @ticks = 0

  def self.ticks = @ticks

  def self.ticks=(value)
    @ticks = value
  end
end

require_relative '../apps/color_cube'

class ColorCubeTest < Minitest::Test
  # Kociemba's six quarter turns, as checked by the reference tests.
  QUARTER_TURNS = [
    [[3, 0, 1, 2, 4, 5, 6, 7], [0, 0, 0, 0, 0, 0, 0, 0],
     [3, 0, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
    [[4, 1, 2, 0, 7, 5, 6, 3], [2, 0, 0, 1, 1, 0, 0, 2],
     [8, 1, 2, 3, 11, 5, 6, 7, 4, 9, 10, 0], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
    [[1, 5, 2, 3, 0, 4, 6, 7], [1, 2, 0, 0, 2, 1, 0, 0],
     [0, 9, 2, 3, 4, 8, 6, 7, 1, 5, 10, 11], [0, 1, 0, 0, 0, 1, 0, 0, 1, 1, 0, 0]],
    [[0, 1, 2, 3, 5, 6, 7, 4], [0, 0, 0, 0, 0, 0, 0, 0],
     [0, 1, 2, 3, 5, 6, 7, 4, 8, 9, 10, 11], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
    [[0, 2, 6, 3, 4, 1, 5, 7], [0, 1, 2, 0, 0, 2, 1, 0],
     [0, 1, 10, 3, 4, 5, 9, 7, 8, 2, 6, 11], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
    [[0, 1, 3, 7, 4, 5, 2, 6], [0, 0, 1, 2, 0, 0, 2, 1],
     [0, 1, 2, 11, 4, 5, 6, 10, 8, 9, 3, 7], [0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 1]]
  ].freeze

  # The reference crate's frozen from_seed FNV-1a fixture (32 seeds).
  GOLDEN_SEEDS = [
    [0, 0xbe13677ae9153cec], [1, 0x1a98bdc3f7ea3946], [2, 0x6813f1ef61f92874],
    [3, 0xb078af3d54f254c0], [4, 0xe629ee7846f3217c], [5, 0x1fd5d76fe43487c2],
    [6, 0x0497da4b7a787b10], [7, 0x97c8467777c10020], [8, 0x1da88ed94bf286aa],
    [9, 0x035248e09f1e1492], [10, 0x64e0ab7402eca964], [11, 0x499555fc05670fd2],
    [12, 0xfa445e5c850e7d70], [13, 0x3a8a3fbf732b9d9a], [14, 0xabdc77dfc9ba9070],
    [15, 0x7c4e575819616662], [16, 0xe107f4c2b41b2b8e], [17, 0x1d158d2433b32a1e],
    [18, 0x95ca90586c5db2da], [19, 0x362e387397b6270a], [20, 0x33474c3becd9daee],
    [21, 0x57a4e2832fafb7b8], [22, 0xeb616322d6e630cc], [23, 0xa25f828ae483a79e],
    [24, 0x51e043f3519f9700], [25, 0x4f7c8df325b7f848], [26, 0x4eec26cdd58151ba],
    [27, 0xe55827c0f3ae73e0], [28, 0x3a901016789c3edc], [29, 0xb4f41d0c8dd57c30],
    [30, 0xa3fa896c9eff3772], [31, 0x8adeb0b5dd89a15a]
  ].freeze

  SCRAMBLE_FIXTURES = {
    [0, 5] => "F2 U B2 L2 F'",
    [0, 25] => "F2 U B2 L2 F' B' U' D2 B D' F2 R L' B2 R2 D' L' B2 L2 D' F B U2 L2 B",
    [0, 32] => "F2 U B2 L2 F' B' U' D2 B D' F2 R L' B2 R2 D' L' B2 L2 D' F B U2 L2 B D' B L U2 F2 D B2",
    [42, 5] => "U2 B2 U2 L' U2",
    [42, 25] => "U2 B2 U2 L' U2 B' L' U2 F' U' R' D B U F L2 B U2 D F2 R F2 R2 U2 F2"
  }.freeze

  def moves(text) = Notation.parse_moves(text).as_slice

  def applied(moves)
    cube = Cube.new
    moves.each { |move| cube.apply(move) }
    cube
  end

  def snapshot(cube) = [cube.cp.dup, cube.co.dup, cube.ep.dup, cube.eo.dup]

  def facelets_with(base, changes)
    faces = base.dup
    changes.each { |index, color| faces[index] = color }
    faces
  end

  def assert_facelet_error(faces, code, message)
    error = assert_raises(CubeError) { Cube.from_facelets(faces) }
    assert_equal code, error.code
    assert_equal message, error.message
  end

  def fnv1a_facelets(cube)
    mask = (1 << 64) - 1
    hash = 0xcbf29ce484222325
    cube.facelets.each do |color|
      hash = ((hash ^ color) * 0x100000001b3) & mask
    end
    hash
  end

  # ---- surface, faces and moves ----

  def test_constants_and_move_surface
    assert_equal 18, N_MOVES
    assert_equal 54, N_FACELETS
    assert_equal 6, N_COLORS
    assert_equal 324, N_OBSERVATIONS
    assert_equal [0, 1, 2, 3, 4, 5], Color::ALL
    assert_equal 18, Move::ALL.size
    assert_equal (0...18).to_a, Move::ALL.map(&:index)
    assert_equal ['U', 'U2', "U'", 'R', 'R2', "R'", 'F', 'F2', "F'",
                  'D', 'D2', "D'", 'L', 'L2', "L'", 'B', 'B2', "B'"], Move::ALL.map(&:to_singmaster)
    assert_nil Move.from_index(18)
    assert_nil Move.from_index(-1)
    assert_equal 17, Move.from_index(17).index
    assert_raises(ArgumentError) { Move.new(18) }
    assert_raises(ArgumentError) { Move.new(-1) }
  end

  def test_move_inverse_quarter_turns_face_and_power
    Move::ALL.each do |move|
      index = move.index
      assert_equal ((index / 3) * 3) + (2 - (index % 3)), move.inverse.index
      assert_equal move, move.inverse.inverse
      assert_equal index % 3 == 1 ? 2 : 1, move.quarter_turns
      assert_equal index / 3, move.face
      assert_equal (index % 3) + 1, move.power
      assert_equal move.to_singmaster, Notation.format([move])
    end
  end

  def test_solved_facelets_follow_face_and_colour_order
    assert Cube::SOLVED.solved?
    assert Cube::SOLVED.valid?
    facelets = Cube::SOLVED.facelets
    assert_equal 54, facelets.size
    # Face order U R F D L B; colour discriminants U D F B R L.
    [0, 4, 2, 1, 5, 3].each_with_index do |color, face|
      9.times { |offset| assert_equal color, facelets[(face * 9) + offset] }
    end
    assert_equal([0, 4, 2, 1, 5, 3], [0, 1, 2, 3, 4, 5].map { |face| facelets[(face * 9) + 4] })
  end

  def test_quarter_turns_match_reference_tables_and_hand_check
    QUARTER_TURNS.each_with_index do |reference, face|
      cube = Cube.new
      cube.apply(Move.new(face * 3))
      assert_equal reference, snapshot(cube)
    end
    cube = Cube.new
    cube.apply(Move.new(0))
    assert_equal [3, 0, 1, 2, 4, 5, 6, 7], cube.cp
    assert_equal [3, 0, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11], cube.ep
    assert_equal 1, cube.cp.index(0) # URF -> UFL
    inverse = Cube.new
    inverse.apply(Move.new(2))
    assert_equal 3, inverse.cp.index(0) # URF -> UBR is U'
  end

  def test_half_and_inverse_turns_are_compositions
    QUARTER_TURNS.each_with_index do |reference, face|
      expected = snapshot(Cube.new)
      1.upto(3) do |power|
        pcube = Cube.from_parts(expected[0], expected[1], expected[2], expected[3])
        expected = [
          Array.new(8) { |i| pcube.cp[reference[0][i]] },
          Array.new(8) { |i| (pcube.co[reference[0][i]] + reference[1][i]) % 3 },
          Array.new(12) { |i| pcube.ep[reference[2][i]] },
          Array.new(12) { |i| (pcube.eo[reference[2][i]] + reference[3][i]) % 2 }
        ]
        actual = Cube.new
        actual.apply(Move.new((face * 3) + power - 1))
        assert_equal expected, snapshot(actual), "face #{face} power #{power}"
      end
    end
  end

  # ---- invariants, orders and golden positions ----

  def test_all_moves_preserve_invariants_and_cancel_inverses
    base = applied(moves("R U2 F' L D B2 R' U F2 D' L2 B U2 R'"))
    Move::ALL.each do |move|
      cube = base.dup
      cube.apply(move)
      assert cube.valid?, "move #{move.index} made an invalid cube"
      cancelled = base.dup
      cancelled.apply(move)
      cancelled.apply_inverse(move)
      assert_equal base, cancelled
    end
  end

  def test_quarter_turns_have_order_four
    base = applied(moves("R U2 F' L D B2 R' U F2 D' L2 B U2 R'"))
    Move::ALL.each do |move|
      cube = base.dup
      4.times { cube.apply(move) }
      assert_equal base, cube, "move #{move.index} is not order 4"
    end
  end

  def test_sexy_moves_have_order_six_and_opposite_faces_commute
    ["R U R' U'", "U R U' R'"].each do |text|
      sequence = moves(text)
      cube = Cube.new
      6.times { cube.apply_all(sequence) }
      assert_equal Cube.new, cube, "#{text} is not order 6"
    end
    base = applied(moves("R U2 F' L D B2 R' U F2 D' L2 B U2 R'"))
    3.times do |face|
      3.times do |first_power|
        3.times do |second_power|
          first = Move.new((face * 3) + first_power)
          opposite = Move.new(((face + 3) * 3) + second_power)
          one_way = base.dup
          one_way.apply(first)
          one_way.apply(opposite)
          other_way = base.dup
          other_way.apply(opposite)
          other_way.apply(first)
          assert_equal one_way, other_way
        end
      end
    end
  end

  def test_superflip_generator_flips_every_edge_only
    cube = applied(moves("U R2 F B R B2 R U2 L B2 R U' D' R2 F R' L B2 U2 F2"))
    assert_equal [0, 1, 2, 3, 4, 5, 6, 7], cube.cp
    assert_equal [0] * 8, cube.co
    assert_equal [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], cube.ep
    assert_equal [1] * 12, cube.eo
    assert cube.valid?
    refute cube.solved?
  end

  # ---- facelets, validation and seeded construction ----

  def test_facelet_round_trips_for_seeded_and_scrambled_cubes
    seeds = (0...100).to_a + [123_456_789]
    seeds.each do |seed|
      cube = Cube.from_seed(seed)
      assert cube.valid?
      refute cube.solved?
      assert_equal cube, Cube.from_facelets(cube.facelets)
    end
    [0, 1, 7, 42].each do |seed|
      cube, = Cube.from_scramble(seed, 25)
      assert cube.valid?
      refute cube.solved?
      assert_equal cube, Cube.from_facelets(cube.facelets)
    end
    assert_equal Cube.new, Cube.from_facelets(Cube::SOLVED.facelets)
  end

  def test_golden_seeds_match_the_reference_hashes
    assert_equal 32, GOLDEN_SEEDS.size
    GOLDEN_SEEDS.each do |seed, expected|
      cube = Cube.from_seed(seed)
      assert cube.valid?
      refute cube.solved?
      assert_equal expected, fnv1a_facelets(cube), "golden hash mismatch for seed #{seed}"
    end
  end

  def test_from_seed_is_deterministic_and_has_valid_orientations
    [0, 1, 42, (2**64) - 1, 0x0123_4567_89ab_cdef].each do |seed|
      assert_equal Cube.from_seed(seed), Cube.from_seed(seed)
    end
    (0...200).each do |seed|
      cube = Cube.from_seed(seed)
      assert_equal 0, cube.co.sum % 3
      assert_equal 0, cube.eo.sum % 2
      assert_equal Cube.parity(cube.cp), Cube.parity(cube.ep)
    end
  end

  def test_scramble_fixtures_and_pruned_walk
    SCRAMBLE_FIXTURES.each do |(seed, turns), expected|
      cube, scramble = Cube.from_scramble(seed, turns)
      assert_equal turns, scramble.len
      assert_equal turns, scramble.as_slice.size
      assert_equal expected, Notation.format(scramble.as_slice), "seed #{seed}, turns #{turns}"
      assert cube.valid?
      refute cube.solved?
      assert_equal cube, applied(scramble.as_slice)
      scramble.as_slice.each_cons(2) do |previous, following|
        a = previous.face
        b = following.face
        refute_equal a, b
        assert b > a if (a - b).abs == 3
      end
    end
    [0, 1, 7, 42].each do |seed|
      [0, 1, 2, 5, 25, 30, 32, 33, 255].each do |turns|
        cube, scramble = Cube.from_scramble(seed, turns)
        expected_len = [turns, MAX_SCRAMBLE_LEN].min
        assert_equal expected_len, scramble.len
        assert_equal expected_len, scramble.as_slice.size
        assert scramble.empty? == (expected_len == 0)
        assert cube.valid?
        if expected_len == 0
          assert_equal Cube.new, cube
        else
          refute cube.solved?
        end
        assert_equal cube, applied(scramble.as_slice)
        scramble.as_slice.each_cons(2) do |previous, following|
          refute_equal previous.face, following.face
          assert following.face > previous.face if (previous.face - following.face).abs == 3
        end
      end
    end
    assert_equal 32, Cube.from_scramble(7, 200)[1].len
    assert_equal Cube.from_scramble(42, 25), Cube.from_scramble(42, 25)
  end

  def test_scramble_public_shape
    scramble = Scramble.new([Move.new(0)] * 32, 2)
    assert_equal 2, scramble.len
    assert_equal 2, scramble.as_slice.size
    refute scramble.empty?
    clamp = Scramble.new([Move.new(1)] * 32, 200)
    assert_equal 32, clamp.as_slice.size
  end

  def test_from_facelets_rejects_malformed_counts_and_centres
    base = Cube::SOLVED.dup.facelets
    assert_facelet_error(facelets_with(base, [[0, Color::D]]), CubeError::MALFORMED_FACELETS,
                         'facelets do not contain nine of each colour')
    assert_facelet_error(facelets_with(base, [[4, Color::D], [31, Color::U]]), CubeError::INVALID_CENTER,
                         'centre facelets do not match the fixed colour scheme')
    assert_equal CubeError::MALFORMED_FACELETS,
                 assert_raises(CubeError) { Cube.from_facelets(base[0, 53]) }.code
    assert_equal CubeError::MALFORMED_FACELETS,
                 assert_raises(CubeError) { Cube.from_facelets(facelets_with(base, [[0, 6]])) }.code
  end

  def test_from_facelets_rejects_permutation_twist_flip_and_parity_errors
    base = Cube::SOLVED.dup.facelets
    assert_facelet_error(facelets_with(base, [[8, Color::L], [36, Color::U]]), CubeError::INVALID_PERMUTATION,
                         'corner or edge pieces are duplicated or missing')
    missing = facelets_with(base, [[9, Color::F], [18, Color::R]])
    assert_equal CubeError::INVALID_PERMUTATION,
                 assert_raises(CubeError) { Cube.from_facelets(missing) }.code
    assert_facelet_error(facelets_with(base, [[8, Color::R], [9, Color::U]]), CubeError::TWIST,
                         'corner twist sum is not divisible by three')
    assert_facelet_error(facelets_with(base, [[5, Color::R], [10, Color::U]]), CubeError::FLIP,
                         'edge flip sum is not even')

    cube = Cube.new
    cube.cp[0], cube.cp[1] = cube.cp[1], cube.cp[0]
    refute cube.valid?
    assert_facelet_error(cube.facelets, CubeError::PARITY,
                         'corner and edge permutation parities differ')
  end

  def test_is_valid_range_checks_do_not_raise
    cube = Cube.new
    cube.cp[0] = 8
    refute cube.valid?
    cube = Cube.new
    cube.eo[3] = 2
    refute cube.valid?
    cube = Cube.new
    cube.ep[0] = 200
    refute cube.valid?
    cube = Cube.new
    cube.co[0] = 3
    refute cube.valid?
    cube = Cube.new
    cube.cp[1] = 0
    refute cube.valid?
  end

  # ---- observation, masks, coordinates and notation ----

  def test_observation_and_action_masks
    (0...20).each do |seed|
      observation = Cube.from_seed(seed).write_observation
      assert_equal 324, observation.size
      assert_equal 54, observation.count(1.0)
      54.times { |facelet| assert_equal 1, observation[(facelet * 6), 6].count(1.0) }
    end
    solved = Cube::SOLVED.write_observation
    assert_equal 1.0, solved[0]
    assert_equal 1.0, solved[(9 * 6) + 4]
    assert_equal 1.0, solved[(20 * 6) + 2]
    assert Cube::SOLVED.write_action_mask.all?(1.0)

    mask = Cube::SOLVED.write_canonical_mask(nil)
    assert mask.all?(1.0)
    Move::ALL.each do |last|
      mask = Cube::SOLVED.write_canonical_mask(last)
      previous = last.face
      expected_zeros = previous <= 2 ? 3 : 6
      assert_equal expected_zeros, mask.count(0.0), "last #{last.index}"
      mask.each_with_index do |value, index|
        following = index / 3
        allowed = previous != following && !((previous - following).abs == 3 && following < previous)
        assert_equal allowed ? 1.0 : 0.0, value
      end
    end
    assert_equal 1.0, Cube::SOLVED.write_canonical_mask(Move.new(0))[9]
    assert_equal 0.0, Cube::SOLVED.write_canonical_mask(Move.new(9))[0]
    assert_equal 1.0, Cube::SOLVED.write_canonical_mask(Move.new(3))[12]
    assert_equal 0.0, Cube::SOLVED.write_canonical_mask(Move.new(12))[3]
  end

  def test_coordinate_round_trips
    cube = Cube.new
    assert_equal 494, cube.slice_combination
    N_TWIST.times do |value|
      cube.write_corner_twist(value)
      assert_equal value, cube.corner_twist
    end
    N_FLIP.times do |value|
      cube.write_edge_flip(value)
      assert_equal value, cube.edge_flip
    end
    N_SLICE.times do |value|
      cube.write_slice_combination(value)
      assert_equal value, cube.slice_combination
    end
    assert_raises(ArgumentError) { cube.write_corner_twist(N_TWIST) }
    assert_raises(ArgumentError) { cube.write_edge_flip(N_FLIP) }
    assert_raises(ArgumentError) { cube.write_slice_combination(N_SLICE) }
    [0, 1, 7, 42, 0x0123_4567_89ab_cdef, (2**64) - 1].each do |seed|
      seeded = Cube.from_seed(seed)
      expected_twist = seeded.corner_twist
      seeded.write_corner_twist(1000)
      assert_equal 1000, seeded.corner_twist
      assert seeded.valid?, "seed #{seed} twist #{expected_twist}"
      seeded.write_edge_flip(1234)
      assert_equal 1234, seeded.edge_flip
      assert seeded.valid?
    end
  end

  def test_notation_round_trip_and_formatting
    Move::ALL.each do |move|
      parsed = Notation.parse_moves(move.to_singmaster)
      assert_equal [move], parsed.as_slice
      out = Array.new(4, 0)
      assert_equal move.to_singmaster.bytesize, Notation.write_singmaster([move], out)
      assert_equal move.to_singmaster.bytes, out[0, move.to_singmaster.bytesize]
    end
    assert_equal '', Notation.format([])
    assert_equal "U R2 F' D L2 B'",
                 Notation.format([Move.new(0), Move.new(4), Move.new(8), Move.new(9), Move.new(13), Move.new(17)])
  end

  def test_notation_parsing_and_errors
    assert Notation.parse_moves('').empty?
    assert Notation.parse_moves("   \t\n ").empty?
    assert_equal [0, 2], Notation.parse_moves("U U'").as_slice.map(&:index)

    ['U3', 'X', "U2'", "U''", 'u', 'R3', 'M', "U '", "U\u00a0U"].each do |token|
      error = assert_raises(ParseError) { Notation.parse_moves(token) }
      assert_equal ParseError::INVALID_TOKEN, error.code
      assert_equal 'invalid Singmaster move token', error.message
    end
    sixty_four = "#{'U ' * 63}U"
    assert_equal 64, Notation.parse_moves(sixty_four).len
    error = assert_raises(ParseError) { Notation.parse_moves("#{'U ' * 64}U") }
    assert_equal ParseError::TOO_MANY_MOVES, error.code
    assert_equal 'too many moves to fit in FixedMoves', error.message
    assert_equal ParseError::TOO_MANY_MOVES, assert_raises(ParseError) { Notation.parse_moves("#{'U ' * 64}X") }.code
    assert_equal ParseError::INVALID_TOKEN, assert_raises(ParseError) { Notation.parse_moves("#{'X ' * 64}U") }.code
  end

  def test_notation_write_buffer_semantics
    exact = Array.new(7, 0xAA)
    assert_equal 7, Notation.write_singmaster([Move.new(0), Move.new(1), Move.new(2)], exact)
    assert_equal "U U2 U'".bytes, exact
    short = Array.new(6, 0xAA)
    error = assert_raises(NotationError) { Notation.write_singmaster([Move.new(0), Move.new(1), Move.new(2)], short) }
    assert_equal NotationError::BUFFER_TOO_SMALL, error.code
    assert_equal 'destination buffer is too small for notation', error.message
    assert_equal [0xAA] * 6, short
    assert_equal 0, Notation.write_singmaster([], [])
  end
end

# App input, controls, independent windows and responsive drawing.
class ColorCubeAppTest < Minitest::Test
  WindowStub = Struct.new(:cw, :ch, :dirty)
  KeyStub = Struct.new(:name, :char, :shift, :ctrl, :alt)
  MouseStub = Struct.new(:kind, :x, :y, :button)

  def key_event(name, char = name, shift: false, ctrl: false, alt: false)
    KeyStub.new(name, char, shift, ctrl, alt)
  end

  def click(app, control)
    x, y, w, h = app.control_rect(control)
    app.mouse(MouseStub.new('down', x + (w / 2), y + (h / 2), 1))
  end

  def started_cube(players = 1)
    app = ColorCube.new
    app.start_game(players)
    app
  end

  def test_face_palette_matches_the_colour_discriminants
    assert_equal [0xFFF4F4F4, 0xFFF2D024, 0xFF1FA84F, 0xFF1E5BC6, 0xFFD62828, 0xFFFF8A1F],
                 ColorCube::FACE_COLORS
  end

  def test_app_keyboard_turns_scramble_and_reset
    app = started_cube
    assert app.cube.solved?
    app.key(key_event('u'))
    expected = Cube.new
    expected.apply(Move.new(0))
    assert_equal expected, app.cube
    assert_equal [0], app.history.map(&:index)
    assert_equal 0, app.focus

    app.key(key_event('u', 'U', shift: true))
    expected.apply(Move.new(2))
    assert_equal expected, app.cube
    assert_equal [0, 2], app.history.map(&:index)

    app.key(key_event('u', '', alt: true))
    expected.apply(Move.new(1))
    assert_equal expected, app.cube
    assert_equal [0, 2, 1], app.history.map(&:index)

    app.key(key_event('r'))
    assert_equal 3, app.history.last.index
    app.key(key_event('n'))
    assert app.cube.solved?
    assert_empty app.history
    assert_nil app.scramble

    app.key(key_event('s'))
    fresh, scramble = Cube.from_scramble(1, 25)
    assert_equal fresh, app.cube
    assert_equal Notation.format(scramble.as_slice), Notation.format(app.scramble.as_slice)
    assert_empty app.history
    refute app.cube.solved?
  end

  def test_app_focus_navigation
    app = started_cube
    app.key(key_event('right'))
    assert_equal 3, app.focus
    app.key(key_event('enter'))
    assert_equal 3, app.history.last.index
    app.key(key_event('down'))
    assert_equal 4, app.focus
    app.key(key_event('space'))
    assert_equal 4, app.history.last.index
    app.key(key_event('tab', "\t"))
    assert_equal 5, app.focus
    app.key(key_event('tab', "\t", shift: true))
    assert_equal 4, app.focus
  end

  def test_app_click_turn_scramble_and_reset_controls
    app = started_cube
    click(app, 6)
    assert_equal 6, app.history.last.index
    assert_equal 6, app.focus
    click(app, 18)
    refute app.cube.solved?
    refute_nil app.scramble
    click(app, 19)
    assert app.cube.solved?
    assert_nil app.scramble
  end

  def test_app_hover_clears_and_windows_are_independent
    app = started_cube
    rect = app.control_rect(0)
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2, 0))
    assert_equal 0, app.hot_control
    app.mouse(MouseStub.new('move', -1, -1, 0))
    assert_equal(-1, app.hot_control)
    app.mouse(MouseStub.new('move', rect[0] + 2, rect[1] + 2, 0))
    app.mouse(MouseStub.new('leave', 0, 0, 0))
    assert_equal(-1, app.hot_control)

    first = started_cube
    second = started_cube
    first.key(key_event('u'))
    assert second.cube.solved?
    assert_empty second.history
    second.key(key_event('r'))
    assert_equal 3, second.history.last.index
    assert_equal 0, first.history.last.index
  end

  def test_flash_highlight_ticks_and_cancels
    Port.ticks = 100
    app = started_cube
    app.key(key_event('r'))
    assert_equal 1, app.flash_face
    assert app.flash_animating?
    assert_operator app.flash_strength, :>, 0
    app.tick
    Port.ticks = 120
    refute app.flash_animating?
    assert_equal 0, app.flash_strength
    app.tick
    assert_equal(-1, app.flash_face)

    app.key(key_event('u'))
    assert app.flash_animating?
    app.scramble_cube
    assert_equal(-1, app.flash_face)
    app.key(key_event('f'))
    app.reset_cube
    assert_equal(-1, app.flash_face)
    app.key(key_event('d'))
    app.closed
    assert_equal(-1, app.flash_face)
  end

  def test_layout_and_draw_fit_the_smallest_window
    [[640, 560], [360, 300], [260, 200], [200, 120]].each do |w, h|
      app = started_cube
      app.window = WindowStub.new(w, h, false)
      assert_operator app.cube_cell, :>=, 2
      assert_operator app.net_left, :>=, 0
      assert_operator app.net_y, :>=, 0
      assert_operator app.net_left + (12 * app.cube_cell), :<=, w
      assert_operator app.net_y + (9 * app.cube_cell), :<=, h
      20.times do |control|
        x, y, rw, rh = app.control_rect(control)
        assert_operator rw, :>, 0
        assert_operator rh, :>, 0
        assert_operator x, :>=, 0
        assert_operator y, :>=, 0
        assert_operator x + rw, :<=, w
        assert_operator y + rh, :<=, h
      end
      app.key(key_event('u'))
      canvas = Canvas.new
      app.draw(canvas)
      assert_operator canvas.calls, :<, 450
    end
  end

  def test_app_opens_single_player_start_screen
    app = ColorCube.new
    assert app.start_open?
    assert_equal 1, app.instance_variable_get(:@start).button_count
    app.draw(Canvas.new)
    app.key(key_event('2', '2'))
    assert app.start_open?
    app.key(key_event('enter'))
    assert app.start_open?
    Port.ticks += StartScreen::FADE_OUT_TICKS
    app.tick
    refute app.start_open?
    app.key(key_event('u'))
    assert_equal [0], app.history.map(&:index)
  end
end
