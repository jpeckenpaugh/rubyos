# Color Cube: a 3x3x3 colour-cube puzzle, with an unfolded net of all six
# faces and controls for every face turn.
#
# The rule machine below is ported from ldlt-color-cube 0.1.0 (crate
# ldlt-color-cube) in jpeckenpaugh/ldlt-games at commit
# b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-color-cube
# Copyright (c) 2026 Jarad Peckenpaugh.
# The crate is dual-licensed MIT OR Apache-2.0; this port uses the MIT terms:
#
# MIT License
#
# Copyright (c) 2026 Jarad Peckenpaugh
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

N_MOVES = 18
N_FACELETS = 54
N_COLORS = 6
N_OBSERVATIONS = N_FACELETS * N_COLORS
MAX_PARSED_MOVES = 64
MAX_SCRAMBLE_LEN = 32
N_TWIST = 2187
N_FLIP = 2048
N_SLICE = 495
SLICE_SOLVED = 494

# Sticker colours in the crate's discriminant order U D F B R L.
module Color
  U = 0
  D = 1
  F = 2
  B = 3
  R = 4
  L = 5
  ALL = [U, D, F, B, R, L].freeze

  def self.index(color) = color
end

# Unsigned 64-bit arithmetic held as two 32-bit limbs, so Spinel's signed
# Integers never overflow and right shifts stay logical.
module U64
  MASK32 = 0xFFFFFFFF
  BASE = 4_294_967_296
  SIGN32 = 0x80000000

  def self.split(value)
    [(value >> 32) & MASK32, value & MASK32]
  end

  def self.join(high, low)
    top = high >= SIGN32 ? high - BASE : high
    (top * BASE) + low
  end

  def self.add(ahi, alo, bhi, blo)
    lo = alo + blo
    carry = 0
    if lo >= BASE
      lo -= BASE
      carry = 1
    end
    [(ahi + bhi + carry) % BASE, lo]
  end

  def self.xor(ahi, alo, bhi, blo)
    [ahi ^ bhi, alo ^ blo]
  end

  def self.shr(ahi, alo, amount)
    return [ahi, alo] if amount <= 0
    return [0, 0] if amount >= 64

    if amount >= 32
      [0, ahi >> (amount - 32)]
    else
      mask = (1 << amount) - 1
      [(ahi >> amount) & MASK32, ((alo >> amount) | ((ahi & mask) << (32 - amount))) & MASK32]
    end
  end

  # Low 64 bits of the product, by 16-bit schoolbook multiplication.
  def self.mul(ahi, alo, bhi, blo)
    a0 = alo & 0xFFFF
    a1 = alo >> 16
    a2 = ahi & 0xFFFF
    a3 = ahi >> 16
    b0 = blo & 0xFFFF
    b1 = blo >> 16
    b2 = bhi & 0xFFFF
    b3 = bhi >> 16
    c0 = a0 * b0
    c1 = (a0 * b1) + (a1 * b0)
    c2 = (a0 * b2) + (a1 * b1) + (a2 * b0)
    c3 = (a0 * b3) + (a1 * b2) + (a2 * b1) + (a3 * b0)
    carry = c0 >> 16
    r0 = c0 & 0xFFFF
    t1 = c1 + carry
    carry = t1 >> 16
    r1 = t1 & 0xFFFF
    t2 = c2 + carry
    carry = t2 >> 16
    r2 = t2 & 0xFFFF
    t3 = c3 + carry
    r3 = t3 & 0xFFFF
    [r2 | (r3 << 16), r0 | (r1 << 16)]
  end
end

# The reference's private SplitMix64 stream (the frozen from_seed contract).
class SplitMix64
  INCREMENT_HI = 0x9E37_79B9
  INCREMENT_LO = 0x7F4A_7C15
  MIX1_HI = 0xBF58_476D
  MIX1_LO = 0x1CE4_E5B9
  MIX2_HI = 0x94D0_49BB
  MIX2_LO = 0x1331_11EB

  def initialize(seed = 0, offset = 0)
    hi, lo = U64.split(seed)
    hi, lo = U64.add(hi, lo, 0, offset) if offset != 0
    @hi = hi
    @lo = lo
  end

  # Returns the next 64 bits split as [high, low] 32-bit limbs.
  def next_limbs
    @hi, @lo = U64.add(@hi, @lo, INCREMENT_HI, INCREMENT_LO)
    zhi = @hi
    zlo = @lo
    zhi, zlo = mix_step(zhi, zlo, 30, MIX1_HI, MIX1_LO)
    zhi, zlo = mix_step(zhi, zlo, 27, MIX2_HI, MIX2_LO)
    shi, slo = U64.shr(zhi, zlo, 31)
    U64.xor(zhi, zlo, shi, slo)
  end

  # The next 64 bits as a signed two's-complement 64-bit Integer.
  def next_u64
    hi, lo = next_limbs
    U64.join(hi, lo)
  end

  # Modulo reduction over the unsigned output; callers use small bounds.
  def next_bounded(bound)
    hi, lo = next_limbs
    (((hi % bound) * (U64::BASE % bound)) + (lo % bound)) % bound
  end

  private

  def mix_step(high, low, shift, mul_high, mul_low)
    shi, slo = U64.shr(high, low, shift)
    high, low = U64.xor(high, low, shi, slo)
    U64.mul(high, low, mul_high, mul_low)
  end
end

# Facelet geometry and the move transitions derived from the net, exactly as
# in the reference crate (no hand-typed move table).
module CubeGeometry
  # Colour indices of the faces in face order U R F D L B.
  FACE_COLOR_INDEX = [0, 4, 2, 1, 5, 3].freeze

  CORNER_FACELETS = [
    [8, 9, 20], [6, 18, 38], [0, 36, 47], [2, 45, 11],
    [29, 26, 15], [27, 44, 24], [33, 53, 42], [35, 17, 51]
  ].freeze

  EDGE_FACELETS = [
    [5, 10], [7, 19], [3, 37], [1, 46], [32, 16], [28, 25],
    [30, 43], [34, 52], [23, 12], [21, 41], [50, 39], [48, 14]
  ].freeze

  FACE_CYCLES = [
    [[2, 8, 6, 0], [5, 7, 3, 1], [18, 36, 45, 9], [19, 37, 46, 10], [20, 38, 47, 11]],
    [[51, 29, 20, 2], [48, 32, 23, 5], [45, 35, 26, 8], [11, 17, 15, 9], [14, 16, 12, 10]],
    [[9, 29, 44, 6], [12, 28, 41, 7], [15, 27, 38, 8], [20, 26, 24, 18], [23, 25, 21, 19]],
    [[51, 42, 24, 15], [52, 43, 25, 16], [53, 44, 26, 17], [29, 35, 33, 27], [32, 34, 30, 28]],
    [[18, 27, 53, 0], [21, 30, 50, 3], [24, 33, 47, 6], [38, 44, 42, 36], [41, 43, 39, 37]],
    [[42, 35, 11, 0], [39, 34, 14, 1], [36, 33, 17, 2], [47, 53, 51, 45], [50, 52, 48, 46]]
  ].freeze

  def self.color_of(facelet)
    FACE_COLOR_INDEX[facelet / 9]
  end

  def self.piece_colors(facelets)
    facelets.map { |triple| triple.map { |facelet| color_of(facelet) } }
  end

  CORNER_COLORS = piece_colors(CORNER_FACELETS).freeze
  EDGE_COLORS = piece_colors(EDGE_FACELETS).freeze

  def self.solved_colors
    out = []
    FACE_COLOR_INDEX.each do |color|
      9.times { out << color }
    end
    out
  end

  SOLVED_COLORS = solved_colors.freeze

  def self.quarter_perm(face)
    perm = Array.new(N_FACELETS) { |index| index }
    FACE_CYCLES[face].each do |cycle|
      k = 0
      while k < 4
        perm[cycle[(k + 1) % 4]] = cycle[k]
        k += 1
      end
    end
    perm
  end

  # Applies first, then second: out[i] = first[second[i]].
  def self.compose(first, second)
    Array.new(N_FACELETS) { |index| first[second[index]] }
  end

  def self.contains3?(haystack, needle)
    haystack[0] == needle || haystack[1] == needle || haystack[2] == needle
  end

  def self.contains2?(haystack, needle)
    haystack[0] == needle || haystack[1] == needle
  end

  def self.same_set3?(observed, piece)
    contains3?(observed, piece[0]) && contains3?(observed, piece[1]) && contains3?(observed, piece[2])
  end

  def self.same_set2?(observed, piece)
    contains2?(observed, piece[0]) && contains2?(observed, piece[1])
  end

  def self.reference_index(observed, reference, count)
    k = 0
    while k < count
      return k if observed[k] == reference

      k += 1
    end
    0
  end

  # Decodes 54 colour indices into the four cubie arrays and an ok flag.
  def self.decode(colours)
    cp, co, corners_ok = decode_corners(colours)
    ep, eo, edges_ok = decode_edges(colours)
    [cp, co, ep, eo, corners_ok && edges_ok]
  end

  def self.decode_corners(colours)
    cp = Array.new(8, 0)
    co = Array.new(8, 0)
    seen = Array.new(8, false)
    ok = true
    i = 0
    while i < 8
      f = CORNER_FACELETS[i]
      observed = [colours[f[0]], colours[f[1]], colours[f[2]]]
      piece = 8
      j = 0
      while j < 8
        piece = j if same_set3?(observed, CORNER_COLORS[j])
        j += 1
      end
      if piece == 8 || seen[piece]
        ok = false
      else
        seen[piece] = true
        cp[i] = piece
        co[i] = reference_index(observed, CORNER_COLORS[piece][0], 3)
      end
      i += 1
    end
    [cp, co, ok]
  end

  def self.decode_edges(colours)
    ep = Array.new(12, 0)
    eo = Array.new(12, 0)
    seen = Array.new(12, false)
    ok = true
    i = 0
    while i < 12
      f = EDGE_FACELETS[i]
      observed = [colours[f[0]], colours[f[1]]]
      piece = 12
      j = 0
      while j < 12
        piece = j if same_set2?(observed, EDGE_COLORS[j])
        j += 1
      end
      if piece == 12 || seen[piece]
        ok = false
      else
        seen[piece] = true
        ep[i] = piece
        eo[i] = reference_index(observed, EDGE_COLORS[piece][0], 2)
      end
      i += 1
    end
    [ep, eo, ok]
  end

  def self.transition(perm)
    colours = Array.new(N_FACELETS) { |index| SOLVED_COLORS[perm[index]] }
    cp, co, ep, eo, = decode(colours)
    [cp, co, ep, eo]
  end

  def self.build_transitions
    out = []
    face = 0
    while face < 6
      quarter = quarter_perm(face)
      half = compose(quarter, quarter)
      inverse = compose(half, quarter)
      out << transition(quarter) << transition(half) << transition(inverse)
      face += 1
    end
    out
  end
end

# Why a facelet array cannot describe a legal 3x3 colour cube.
class CubeError < StandardError
  MALFORMED_FACELETS = :malformed_facelets
  INVALID_CENTER = :invalid_center
  INVALID_PERMUTATION = :invalid_permutation
  TWIST = :twist
  FLIP = :flip
  PARITY = :parity

  MESSAGES = {
    MALFORMED_FACELETS => 'facelets do not contain nine of each colour',
    INVALID_CENTER => 'centre facelets do not match the fixed colour scheme',
    INVALID_PERMUTATION => 'corner or edge pieces are duplicated or missing',
    TWIST => 'corner twist sum is not divisible by three',
    FLIP => 'edge flip sum is not even',
    PARITY => 'corner and edge permutation parities differ'
  }.freeze

  attr_reader :code

  def initialize(code)
    @code = code
    super(MESSAGES[code])
  end
end

# One of the 18 face turns, as a discrete action index in 0..17.
class Move
  NAMES = ['U', 'U2', "U'", 'R', 'R2', "R'", 'F', 'F2', "F'",
           'D', 'D2', "D'", 'L', 'L2', "L'", 'B', 'B2', "B'"].freeze

  attr_reader :index

  def initialize(index)
    raise ArgumentError, 'move index out of range' unless index.is_a?(Integer) && index >= 0 && index < N_MOVES

    @index = index
  end

  ALL = (0...N_MOVES).map { |index| new(index) }.freeze

  def self.from_index(index)
    return nil unless index.is_a?(Integer) && index >= 0 && index < N_MOVES

    new(index)
  end

  def inverse = Move.new(((@index / 3) * 3) + (2 - (@index % 3)))
  def quarter_turns = @index % 3 == 1 ? 2 : 1
  def face = @index / 3
  def power = (@index % 3) + 1
  def to_singmaster = NAMES[@index]
  def to_s = to_singmaster
  def to_i = @index
  def ==(other) = other.is_a?(Move) && other.index == @index
  alias eql? ==
  def hash = @index.hash
end

# A fixed-capacity parsed move list (at most 64 moves).
class FixedMoves
  attr_reader :moves

  def initialize(moves)
    @moves = moves.dup.freeze
  end

  def as_slice = @moves
  def len = @moves.size
  def length = @moves.size
  def size = @moves.size
  def empty? = @moves.empty?
  def ==(other) = other.is_a?(FixedMoves) && other.moves == @moves
  alias eql? ==
  def hash = @moves.hash
end

class NotationError < StandardError
  BUFFER_TOO_SMALL = :buffer_too_small
  attr_reader :code

  def initialize(code)
    @code = code
    super('destination buffer is too small for notation')
  end
end

class ParseError < StandardError
  INVALID_TOKEN = :invalid_token
  TOO_MANY_MOVES = :too_many_moves
  MESSAGES = {
    INVALID_TOKEN => 'invalid Singmaster move token',
    TOO_MANY_MOVES => 'too many moves to fit in FixedMoves'
  }.freeze
  attr_reader :code

  def initialize(code)
    @code = code
    super(MESSAGES[code])
  end
end

# Singmaster formatting and parsing: uppercase tokens, single spaces.
module Notation
  def self.format(moves)
    out = +''
    index = 0
    while index < moves.size
      out << moves[index].to_singmaster
      out << ' ' if index + 1 < moves.size
      index += 1
    end
    out
  end

  # Writes UTF-8 bytes into out (an Array of byte Integers); all or nothing.
  def self.write_singmaster(moves, out)
    text = format(moves)
    raise NotationError, NotationError::BUFFER_TOO_SMALL if out.size < text.bytesize

    index = 0
    while index < text.bytesize
      out[index] = text.getbyte(index)
      index += 1
    end
    text.bytesize
  end

  def self.ascii_space?(byte)
    byte == 32 || byte.between?(9, 13)
  end

  def self.tokens(input)
    result = []
    current = +''
    index = 0
    while index < input.bytesize
      byte = input.getbyte(index)
      if ascii_space?(byte)
        result << current unless current.empty?
        current = +''
      else
        current << byte.chr
      end
      index += 1
    end
    result << current unless current.empty?
    result
  end

  def self.parse_token(token)
    index = Move::NAMES.index(token)
    index.nil? ? nil : Move.new(index)
  end

  def self.parse_moves(input)
    moves = []
    tokens(input).each do |token|
      raise ParseError, ParseError::TOO_MANY_MOVES if moves.size == MAX_PARSED_MOVES

      move = parse_token(token)
      raise ParseError, ParseError::INVALID_TOKEN if move.nil?

      moves << move
    end
    FixedMoves.new(moves)
  end
end

# A fixed-capacity random-walk scramble.
class Scramble
  attr_reader :moves, :len

  def initialize(moves = [], len = nil)
    @moves = Array.new(MAX_SCRAMBLE_LEN, Move.new(0))
    index = 0
    while index < moves.size && index < MAX_SCRAMBLE_LEN
      @moves[index] = moves[index]
      index += 1
    end
    @len = len.nil? ? [moves.size, MAX_SCRAMBLE_LEN].min : len
  end

  def as_slice
    count = @len < MAX_SCRAMBLE_LEN ? @len : MAX_SCRAMBLE_LEN
    @moves[0, count]
  end

  def length = @len
  def empty? = @len == 0
  def ==(other) = other.is_a?(Scramble) && other.as_slice == as_slice
  alias eql? ==
  def hash = as_slice.hash
end

# A legal-or-not cubie-level cube state, and its facelet conversions.
class Cube
  TRANSITIONS = CubeGeometry.build_transitions.freeze

  attr_accessor :cp, :co, :ep, :eo

  def initialize(parts = nil)
    if parts.nil?
      @cp = [0, 1, 2, 3, 4, 5, 6, 7]
      @co = [0] * 8
      @ep = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
      @eo = [0] * 12
    else
      @cp = parts[0].dup
      @co = parts[1].dup
      @ep = parts[2].dup
      @eo = parts[3].dup
    end
  end

  def self.from_parts(corners, twists, edges, flips)
    new([corners, twists, edges, flips])
  end

  SOLVED = new.freeze

  def dup
    Cube.from_parts(@cp, @co, @ep, @eo)
  end

  def ==(other)
    other.is_a?(Cube) && @cp == other.cp && @co == other.co && @ep == other.ep && @eo == other.eo
  end
  alias eql? ==

  def hash = [@cp, @co, @ep, @eo].hash

  def self.parity(values)
    inversions = 0
    i = 0
    while i < values.size
      j = i + 1
      while j < values.size
        inversions += 1 if values[i] > values[j]
        j += 1
      end
      i += 1
    end
    inversions % 2
  end

  def self.permutation?(values, count)
    seen = Array.new(count, false)
    values.each do |value|
      return false unless value.is_a?(Integer) && value >= 0 && value < count && !seen[value]

      seen[value] = true
    end
    true
  end

  def solved?
    index = 0
    while index < 8
      return false unless @cp[index] == index
      return false unless @co[index] == 0

      index += 1
    end
    index = 0
    while index < 12
      return false unless @ep[index] == index
      return false unless @eo[index] == 0

      index += 1
    end
    true
  end

  def values_in_range?(values, limit)
    index = 0
    while index < values.size
      value = values[index]
      return false unless value.is_a?(Integer) && value >= 0 && value < limit

      index += 1
    end
    true
  end

  def orientation_sums_valid?
    twist = 0
    index = 0
    while index < @co.size
      twist += @co[index]
      index += 1
    end
    flip = 0
    index = 0
    while index < @eo.size
      flip += @eo[index]
      index += 1
    end
    twist % 3 == 0 && flip.even?
  end

  def valid?
    return false unless values_in_range?(@cp, 8) && values_in_range?(@co, 3)
    return false unless values_in_range?(@ep, 12) && values_in_range?(@eo, 2)
    return false unless Cube.permutation?(@cp, 8) && Cube.permutation?(@ep, 12)
    return false unless orientation_sums_valid?

    Cube.parity(@cp) == Cube.parity(@ep)
  end

  def apply(move)
    index = move.index
    raise ArgumentError, 'move index out of range' unless index >= 0 && index < N_MOVES

    transition = TRANSITIONS[index]
    sources_cp = transition[0]
    deltas_co = transition[1]
    sources_ep = transition[2]
    deltas_eo = transition[3]
    new_cp = Array.new(8, 0)
    new_co = Array.new(8, 0)
    i = 0
    while i < 8
      source = sources_cp[i]
      new_cp[i] = @cp[source]
      new_co[i] = (@co[source] + deltas_co[i]) % 3
      i += 1
    end
    new_ep = Array.new(12, 0)
    new_eo = Array.new(12, 0)
    i = 0
    while i < 12
      source = sources_ep[i]
      new_ep[i] = @ep[source]
      new_eo[i] = (@eo[source] + deltas_eo[i]) % 2
      i += 1
    end
    @cp = new_cp
    @co = new_co
    @ep = new_ep
    @eo = new_eo
    self
  end

  def apply_all(moves)
    moves.each { |move| apply(move) }
    self
  end

  def apply_inverse(move)
    apply(move.inverse)
  end

  def facelets
    colors = Array.new(N_FACELETS, 0)
    face = 0
    while face < 6
      colors[(face * 9) + 4] = CubeGeometry::FACE_COLOR_INDEX[face]
      face += 1
    end
    position = 0
    while position < 8
      piece = @cp[position]
      orientation = @co[position]
      piece_colors = CubeGeometry::CORNER_COLORS[piece]
      facelets_at = CubeGeometry::CORNER_FACELETS[position]
      k = 0
      while k < 3
        colors[facelets_at[(k + orientation) % 3]] = piece_colors[k]
        k += 1
      end
      position += 1
    end
    position = 0
    while position < 12
      piece = @ep[position]
      orientation = @eo[position]
      piece_colors = CubeGeometry::EDGE_COLORS[piece]
      facelets_at = CubeGeometry::EDGE_FACELETS[position]
      k = 0
      while k < 2
        colors[facelets_at[(k + orientation) % 2]] = piece_colors[k]
        k += 1
      end
      position += 1
    end
    colors
  end

  def self.from_facelets(facelets)
    raise CubeError, CubeError::MALFORMED_FACELETS unless facelets.is_a?(Array) && facelets.size == N_FACELETS

    counts = [0, 0, 0, 0, 0, 0]
    facelets.each do |color|
      raise CubeError, CubeError::MALFORMED_FACELETS unless color.is_a?(Integer) && color >= 0 && color < N_COLORS

      counts[color] += 1
    end
    counts.each { |count| raise CubeError, CubeError::MALFORMED_FACELETS unless count == 9 }
    face = 0
    while face < 6
      expected = CubeGeometry::FACE_COLOR_INDEX[face]
      raise CubeError, CubeError::INVALID_CENTER unless facelets[(face * 9) + 4] == expected

      face += 1
    end
    cp, co, ep, eo, ok = CubeGeometry.decode(facelets)
    raise CubeError, CubeError::INVALID_PERMUTATION unless ok

    twist = 0
    co.each { |value| twist += value }
    raise CubeError, CubeError::TWIST unless twist % 3 == 0

    flip = 0
    eo.each { |value| flip += value }
    raise CubeError, CubeError::FLIP unless flip.even?
    raise CubeError, CubeError::PARITY unless Cube.parity(cp) == Cube.parity(ep)

    Cube.from_parts(cp, co, ep, eo)
  end

  # One uniform-state draw from the frozen 36-draw contract.
  def self.uniform_state(rng)
    cp = [0, 1, 2, 3, 4, 5, 6, 7]
    i = 0
    while i < 7
      j = i + rng.next_bounded(8 - i)
      cp[i], cp[j] = cp[j], cp[i]
      i += 1
    end
    co = Array.new(8, 0)
    twist = 0
    i = 0
    while i < 7
      co[i] = rng.next_bounded(3)
      twist += co[i]
      i += 1
    end
    co[7] = (3 - (twist % 3)) % 3
    ep = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    i = 0
    while i < 11
      j = i + rng.next_bounded(12 - i)
      ep[i], ep[j] = ep[j], ep[i]
      i += 1
    end
    eo = Array.new(12, 0)
    flip = 0
    i = 0
    while i < 11
      eo[i] = rng.next_bounded(2)
      flip += eo[i]
      i += 1
    end
    eo[11] = flip % 2
    ep[10], ep[11] = ep[11], ep[10] if parity(cp) != parity(ep)
    Cube.from_parts(cp, co, ep, eo)
  end

  def self.from_seed(seed)
    offset = 0
    loop do
      cube = uniform_state(SplitMix64.new(seed, offset))
      return cube unless cube.solved?

      offset += 1
      raise RangeError, 'from_seed could not leave the solved state after 1024 attempts' if offset >= 1024
    end
  end

  def self.acceptable?(last_index, candidate_index)
    return true if last_index < 0

    previous = last_index / 3
    following = candidate_index / 3
    return false if previous == following

    difference = previous > following ? previous - following : following - previous
    !(difference == 3 && following < previous)
  end

  def self.next_accepted_move(rng, last_index)
    loop do
      index = rng.next_bounded(N_MOVES)
      return index if acceptable?(last_index, index)
    end
  end

  def self.from_scramble(seed, turns)
    turns = 0 if turns < 0
    turns = MAX_SCRAMBLE_LEN if turns > MAX_SCRAMBLE_LEN
    offset = 0
    loop do
      rng = SplitMix64.new(seed, offset)
      cube = Cube.new
      scramble_moves = []
      last_index = -1
      previous_cube = Cube.new
      previous_last = -1
      slot = 0
      while slot < turns
        candidate = next_accepted_move(rng, last_index)
        previous_cube = cube.dup
        previous_last = last_index
        cube.apply(Move.new(candidate))
        scramble_moves << Move.new(candidate)
        last_index = candidate
        slot += 1
      end
      return [cube, Scramble.new(scramble_moves)] if turns == 0 || !cube.solved?

      redraws = 0
      while redraws < 64
        candidate = next_accepted_move(rng, previous_last)
        trial = previous_cube.dup
        trial.apply(Move.new(candidate))
        unless trial.solved?
          scramble_moves[turns - 1] = Move.new(candidate)
          return [trial, Scramble.new(scramble_moves)]
        end
        redraws += 1
      end
      offset += 1
      raise RangeError, 'from_scramble could not leave the solved state after 1024 walks' if offset >= 1024
    end
  end

  def write_observation(out = nil)
    out ||= Array.new(N_OBSERVATIONS, 0.0)
    index = 0
    while index < N_OBSERVATIONS
      out[index] = 0.0
      index += 1
    end
    colors = facelets
    facelet = 0
    while facelet < N_FACELETS
      out[(facelet * N_COLORS) + colors[facelet]] = 1.0
      facelet += 1
    end
    out
  end

  def write_action_mask(out = nil)
    out ||= Array.new(N_MOVES, 0.0)
    index = 0
    while index < N_MOVES
      out[index] = 1.0
      index += 1
    end
    out
  end

  def write_canonical_mask(last, out = nil)
    out ||= Array.new(N_MOVES, 0.0)
    last_index = last.nil? ? -1 : last.index
    raise ArgumentError, 'move index out of range' if last_index >= N_MOVES || last_index < -1

    index = 0
    while index < N_MOVES
      out[index] = Cube.acceptable?(last_index, index) ? 1.0 : 0.0
      index += 1
    end
    out
  end

  def corner_twist
    value = 0
    place = 1
    index = 0
    while index < 7
      value += @co[index] * place
      place *= 3
      index += 1
    end
    value
  end

  def write_corner_twist(value)
    raise ArgumentError, "corner twist out of range (must be < #{N_TWIST})" if value < 0 || value >= N_TWIST

    rest = value
    sum = 0
    index = 0
    while index < 7
      digit = rest % 3
      @co[index] = digit
      sum += digit
      rest /= 3
      index += 1
    end
    @co[7] = (3 - (sum % 3)) % 3
    self
  end

  def edge_flip
    value = 0
    place = 1
    index = 0
    while index < 11
      value += @eo[index] * place
      place *= 2
      index += 1
    end
    value
  end

  def write_edge_flip(value)
    raise ArgumentError, "edge flip out of range (must be < #{N_FLIP})" if value < 0 || value >= N_FLIP

    rest = value
    sum = 0
    index = 0
    while index < 11
      digit = rest % 2
      @eo[index] = digit
      sum += digit
      rest /= 2
      index += 1
    end
    @eo[11] = sum % 2
    self
  end

  def self.binomial(n, k)
    return 0 if k > n

    result = 1
    i = 0
    while i < k
      result = (result * (n - i)) / (i + 1)
      i += 1
    end
    result
  end

  def self.unrank_slice(rank)
    remaining = rank
    positions = Array.new(4, 0)
    k = 4
    while k >= 1
      p = 11
      p -= 1 while Cube.binomial(p, k) > remaining
      positions[k - 1] = p
      remaining -= Cube.binomial(p, k)
      k -= 1
    end
    positions
  end

  def slice_combination
    positions = []
    position = 0
    while position < 12
      positions << position if @ep[position] >= 8
      position += 1
    end
    raise ArgumentError, 'ep is not a permutation' unless positions.size == 4

    rank = 0
    index = 0
    while index < positions.size
      rank += Cube.binomial(positions[index], index + 1)
      index += 1
    end
    rank
  end

  def write_slice_combination(value)
    raise ArgumentError, "slice combination out of range (must be < #{N_SLICE})" if value < 0 || value >= N_SLICE

    targets = Cube.unrank_slice(value)
    middle = []
    other = []
    @ep.each do |piece|
      if piece >= 8
        raise ArgumentError, 'ep is not a permutation' if middle.size >= 4

        middle << piece
      else
        raise ArgumentError, 'ep is not a permutation' if other.size >= 8

        other << piece
      end
    end
    raise ArgumentError, 'ep is not a permutation' unless middle.size == 4 && other.size == 8

    next_middle = 0
    next_other = 0
    position = 0
    while position < 12
      if targets.include?(position)
        @ep[position] = middle[next_middle]
        next_middle += 1
      else
        @ep[position] = other[next_other]
        next_other += 1
      end
      position += 1
    end
    self
  end
end

# A sticker with a rounded dark edge, an inset face and a top-left bevel.
module ColorCubeArt
  def self.sticker(canvas, x, y, side, color)
    if side >= 10
      radius = (side / 8).clamp(2, 6)
      edge = Gfx.mix256(color, 0xFF000000, 92)
      canvas.rrect(x, y, side, side, radius, edge)
      inner = side - 2
      canvas.rrect(x + 1, y + 1, inner, inner, [radius - 1, 1].max, color)
      return if inner < 7

      highlight = Gfx.mix256(color, 0xFFFFFFFF, 72)
      shadow = Gfx.mix256(color, 0xFF000000, 48)
      canvas.fill(x + 2, y + 1, inner - 4, 1, highlight)
      canvas.fill(x + 1, y + 2, 1, inner - 4, highlight)
      canvas.fill(x + 2, y + side - 2, inner - 4, 1, shadow)
    elsif side >= 4
      canvas.rrect(x, y, side, side, side >= 6 ? 1 : 0, color)
    else
      canvas.fill(x, y, side, side, color)
    end
  end
end

require_relative '../lib/start_screen'

module ColorCubeStart
  include StartScreenHost

  def start_game(players)
    @mode = players == 2 ? ColorCube::MODE_TWO_PLAYERS : ColorCube::MODE_COMPUTER
    @turn = 0
    @winner = -1
    reset_cube
    @start.close
    invalidate
  end

  def draw_header(canvas)
    status = if @cube.solved?
               'Solved!'
             else
               "Scrambled • #{@history.size} move#{'s' unless @history.size == 1}"
             end
    if @mode == ColorCube::MODE_TWO_PLAYERS
      status = if @winner >= 0
                 "Player #{@winner + 1} solved it! Press N for a rematch"
               else
                 "Player #{@turn + 1}'s turn  •  #{status}"
               end
    end
    status = "#{status} • Last: #{@history[-1].to_singmaster}" unless @history.empty? || compact?
    color = @cube.solved? ? Theme::GREEN : Theme::TEXT
    if tiny? || compact?
      UI.text_fit(canvas, margin, margin, status, width - (2 * margin), color, Gfx::SMALL)
    else
      canvas.text(margin, margin + 6, status, color, Gfx::TITLE)
    end
  end
end

class ColorCube < App
  include ColorCubeStart

  MODE_COMPUTER = 1
  MODE_TWO_PLAYERS = 2
  TURN_CONTROLS = 18
  SCRAMBLE_CONTROL = 18
  RESET_CONTROL = 19
  CONTROL_COUNT = 20
  SCRAMBLE_TURNS = 25
  FLASH_TICKS = 20

  FACE_KEYS = %w[u r f d l b].freeze
  FACE_NAMES = %w[U R F D L B].freeze
  FACE_COLS = [1, 2, 1, 1, 0, 3].freeze
  FACE_ROWS = [0, 1, 1, 2, 1, 1].freeze
  # Empty net grid cells that sit beside each face, in face order U R F D L B.
  FACE_TAG_CELLS = [[2, 0], [6, 2], [2, 2], [2, 6], [0, 2], [9, 2]].freeze
  # Face colours in face order U R F D L B, matching the facelets.
  FACE_TURN_COLORS = [
    0xFFF4F4F4, # U white
    0xFFD62828, # R red
    0xFF1FA84F, # F green
    0xFFF2D024, # D yellow
    0xFFFF8A1F, # L orange
    0xFF1E5BC6  # B blue
  ].freeze
  # Indexed by the Color discriminant order U D F B R L.
  FACE_COLORS = [
    0xFFF4F4F4, # U white
    0xFFF2D024, # D yellow
    0xFF1FA84F, # F green
    0xFF1E5BC6, # B blue
    0xFFD62828, # R red
    0xFFFF8A1F  # L orange
  ].freeze
  STICKER_BORDER = 0xFF11121A
  LABEL_DARK = 0xFF16171F
  LABEL_LIGHT = 0xFFFFFFFF

  attr_reader :cube, :history, :scramble, :focus, :hot_control, :flash_face, :mode, :turn, :winner

  def title = 'Color Cube'
  def icon_glyph = '■'
  def icon_color = 0xFF8B5CF6
  def initial_size = [640, 560]

  def initialize
    super
    @cube = Cube.new
    @history = []
    @scramble = nil
    @seed = 0
    @focus = 0
    @hot_control = -1
    @flash_face = -1
    @flash_at = 0
    @mode = MODE_COMPUTER
    @turn = 0
    @winner = -1
    @start = StartScreen.new(self, 'Solve the scrambled cube')
  end

  # ---- actions ----

  def apply_move(move)
    return if @mode == MODE_TWO_PLAYERS && @winner >= 0

    @cube.apply(move)
    @history << move
    @history.shift if @history.size > 64
    @focus = move.index
    @flash_face = move.face
    @flash_at = Port.ticks
    if @mode == MODE_TWO_PLAYERS
      if @cube.solved? && !@history.empty?
        @winner = @turn
      else
        @turn = 1 - @turn
      end
    end
    invalidate
  end

  def scramble_cube
    @seed += 1
    @cube, @scramble = Cube.from_scramble(@seed, SCRAMBLE_TURNS)
    @history = []
    @winner = -1
    clear_flash
    invalidate
  end

  def reset_cube
    @cube = Cube.new
    @scramble = nil
    @history = []
    @winner = -1
    @turn = 0 if @mode == MODE_TWO_PLAYERS
    clear_flash
    invalidate
  end

  def clear_flash
    @flash_face = -1
    @flash_at = 0
  end

  def flash_animating? = @flash_face >= 0 && (Port.ticks - @flash_at) < FLASH_TICKS

  def flash_strength
    return 0 if @flash_face < 0

    elapsed = Port.ticks - @flash_at
    return 0 if elapsed < 0 || elapsed >= FLASH_TICKS

    ((FLASH_TICKS - elapsed) * 96) / FLASH_TICKS
  end

  def tick
    return if @start.open? || @flash_face < 0

    clear_flash unless flash_animating?
    invalidate
  end

  def closed = clear_flash

  def activate_control(control)
    return if @start.open? || control < 0 || control >= CONTROL_COUNT
    return if @mode == MODE_TWO_PLAYERS && @winner >= 0 && control < SCRAMBLE_CONTROL

    @focus = control
    if control < TURN_CONTROLS
      apply_move(Move.new(control))
    elsif control == SCRAMBLE_CONTROL
      scramble_cube
    else
      reset_cube
    end
  end

  # ---- events ----

  def key(event)
    return if event.ctrl

    return if start_key?(event)

    name = event.name
    case name
    when 'left', 'right', 'up', 'down' then move_focus(name)
    when 'tab' then move_focus_tab(event.shift)
    when 'enter', 'space' then activate_control(@focus)
    else letter_key(event)
    end
  end

  def letter_key(event)
    face = FACE_KEYS.index(event.name)
    if face
      power_offset = if event.shift
                       2
                     else
                       (event.alt ? 1 : 0)
                     end
      activate_control((face * 3) + power_offset)
    elsif event.name == 's'
      scramble_cube
    elsif event.name == 'n'
      reset_cube
    end
  end

  def move_focus_tab(backward)
    delta = backward ? -1 : 1
    @focus = (@focus + delta) % CONTROL_COUNT
    invalidate
  end

  def move_focus(direction)
    if @focus < TURN_CONTROLS
      face = @focus / 3
      power = @focus % 3
      case direction
      when 'left' then face = (face + 5) % 6
      when 'right' then face = (face + 1) % 6
      when 'up' then power = (power + 2) % 3
      else
        if power == 2
          @focus = SCRAMBLE_CONTROL
          invalidate
          return
        end
        power = (power + 1) % 3
      end
      @focus = (face * 3) + power
    else
      action = @focus - SCRAMBLE_CONTROL
      case direction
      when 'left', 'right' then action = 1 - action
      else @focus = 2
      end
      @focus = SCRAMBLE_CONTROL + action
    end
    invalidate
  end

  def mouse(event)
    return if start_mouse?(event)

    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end

    control = control_at(event.x, event.y)
    case event.kind
    when 'move' then hover(control)
    when 'down' then activate_control(control) if control >= 0
    end
  end

  def clear_hover
    return if @hot_control < 0

    @hot_control = -1
    invalidate
  end

  def hover(control)
    return if control == @hot_control

    @hot_control = control
    invalidate
  end

  # ---- geometry ----

  def compact? = width < 360 || height < 300
  def tiny? = width < 260 || height < 200

  def margin
    if tiny?
      3
    else
      (compact? ? 8 : 16)
    end
  end

  def header_h
    if tiny?
      13
    else
      (compact? ? 22 : 52)
    end
  end

  def footer_h
    if tiny?
      0
    else
      (compact? ? 18 : 28)
    end
  end

  def action_h
    if tiny?
      14
    else
      (compact? ? 22 : 30)
    end
  end

  def turn_h
    if tiny?
      13
    else
      (compact? ? 20 : 28)
    end
  end

  def gap
    if tiny?
      1
    else
      (compact? ? 4 : 8)
    end
  end

  def turn_gap
    if tiny?
      1
    else
      (compact? ? 3 : 6)
    end
  end

  def sidebar? = width >= 540 && height >= 360

  def sidebar_w
    if sidebar?
      width >= 700 ? 210 : 180
    else
      0
    end
  end

  def controls_bottom = height - margin - footer_h

  def turn_header_h
    return 0 if tiny?

    compact? ? 8 : 16
  end

  def turn_header_gap
    return 0 if tiny?

    compact? ? 2 : 4
  end

  def turn_grid_h = turn_header_h + turn_header_gap + (3 * turn_h) + (2 * turn_gap)
  def turn_grid_top = controls_bottom - turn_grid_h
  def action_top = turn_grid_top - gap - action_h
  def net_top = margin + header_h + gap
  def net_height = [action_top - gap - net_top, 9].max
  def net_area_x = margin
  def net_area_w = width - (2 * margin) - (sidebar? ? sidebar_w + gap : 0)
  def cube_cell = [net_area_w / 12, net_height / 9].min.clamp(2, 64)
  def net_left = net_area_x + ((net_area_w - (12 * cube_cell)) / 2)
  def net_y = net_top + ((net_height - (9 * cube_cell)) / 2)
  def sidebar_x = width - margin - sidebar_w
  def sidebar_y = net_top
  def sidebar_h = net_height

  def turn_column_w
    room = width - (2 * margin) - (5 * turn_gap)
    room / 6
  end

  def turn_button_rect(index)
    face = index / 3
    power = index % 3
    x = margin + (face * (turn_column_w + turn_gap))
    y = turn_grid_top + turn_header_h + turn_header_gap + (power * (turn_h + turn_gap))
    [x, y, turn_column_w, turn_h]
  end

  def action_button_rect(control)
    index = control - SCRAMBLE_CONTROL
    w = (width - (2 * margin) - gap) / 2
    x = margin + (index * (w + gap))
    [x, action_top, w, action_h]
  end

  def control_rect(control)
    return [0, 0, 0, 0] if control < 0 || control >= CONTROL_COUNT

    control < TURN_CONTROLS ? turn_button_rect(control) : action_button_rect(control)
  end

  def control_at(x, y)
    index = 0
    while index < CONTROL_COUNT
      return index if UI.inside?(control_rect(index), x, y)

      index += 1
    end
    -1
  end

  def control_label(control)
    return Move::NAMES[control] if control < TURN_CONTROLS

    control == SCRAMBLE_CONTROL ? 'Scramble' : 'Reset'
  end

  # ---- drawing ----

  def draw(canvas)
    return if start_draw?(canvas)

    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_cube(canvas)
    draw_sidebar(canvas) if sidebar?
    draw_controls(canvas)
    draw_footer(canvas) if footer_h > 0
  end

  def draw_cube(canvas)
    colors = @cube.facelets
    cell = cube_cell
    gap_px = if cell >= 16
               2
             else
               (cell >= 8 ? 1 : 0)
             end
    face = 0
    while face < 6
      face_x = net_left + (FACE_COLS[face] * 3 * cell)
      face_y = net_y + (FACE_ROWS[face] * 3 * cell)
      draw_face(canvas, colors, face, face_x, face_y, cell, gap_px)
      face += 1
    end
    if @flash_face >= 0
      glow = flash_strength
      if glow > 0
        glow_x = net_left + (FACE_COLS[@flash_face] * 3 * cell)
        glow_y = net_y + (FACE_ROWS[@flash_face] * 3 * cell)
        draw_face_glow(canvas, @flash_face, glow_x, glow_y, cell, glow)
      end
    end
    face = 0
    while face < 6
      draw_face_tag(canvas, face, cell)
      face += 1
    end
  end

  def draw_face(canvas, colors, face, face_x, face_y, cell, gap_px)
    glow = face == @flash_face ? flash_strength : 0
    offset = 0
    while offset < 9
      row = offset / 3
      column = offset % 3
      color = FACE_COLORS[colors[(face * 9) + offset]]
      color = Gfx.mix256(color, 0xFFFFFFFF, glow) if glow > 0
      x = face_x + (column * cell) + gap_px
      y = face_y + (row * cell) + gap_px
      side = cell - (2 * gap_px)
      ColorCubeArt.sticker(canvas, x, y, side, color)
      offset += 1
    end
  end

  def draw_face_glow(canvas, face, face_x, face_y, cell, glow)
    return if cell < 8

    span = 3 * cell
    color = FACE_TURN_COLORS[face]
    alpha = [(glow * 2) + 80, 255].min
    canvas.rrect_line(face_x - 1, face_y - 1, span + 2, span + 2, 5, Gfx.alpha(color, alpha))
  end

  def draw_face_tag(canvas, face, cell)
    return if cell < 10

    column, row = FACE_TAG_CELLS[face]
    tag_w = (cell - 1).clamp(10, 20)
    tag_h = (cell - 4).clamp(8, 14)
    cell_x = net_left + (column * cell)
    cell_y = net_y + (row * cell)
    x = cell_x + ((cell - tag_w) / 2)
    y = cell_y + ((cell - tag_h) / 2)
    color = FACE_TURN_COLORS[face]
    canvas.rrect(x, y, tag_w, tag_h, 3, color)
    text_color = [0, 3].include?(face) ? LABEL_DARK : LABEL_LIGHT
    canvas.text_center(x, y, tag_w, tag_h, FACE_NAMES[face], text_color, Gfx::SMALL)
  end

  def draw_sidebar(canvas)
    x = sidebar_x
    y = sidebar_y
    w = sidebar_w
    h = sidebar_h
    canvas.rrect(x, y, w, h, 10, Theme::PANEL)
    canvas.rrect_line(x, y, w, h, 10, Theme::BORDER)
    pad = 12
    columns = [(w - (2 * pad)) / UI.mono_w, 4].max
    cursor_y = y + pad
    canvas.text(x + pad, cursor_y, 'Scramble', Theme::TEXT, Gfx::SMALL)
    cursor_y += 20
    if @scramble && !@scramble.empty?
      text = Notation.format(@scramble.as_slice)
      color = Theme::TEXT
    else
      text = 'Press Scramble'
      color = Theme::FAINT
    end
    max_scramble = [((h * 2 / 5) - 24) / 17, 1].max
    cursor_y = draw_wrapped(canvas, text, x + pad, cursor_y, columns, max_scramble, color, false)

    cursor_y += 6
    return if cursor_y > y + h - 24

    canvas.fill(x + pad, cursor_y, w - (2 * pad), 1, Theme::BORDER)
    cursor_y += 8
    canvas.text(x + pad, cursor_y, 'Move History', Theme::TEXT, Gfx::SMALL)
    cursor_y += 20
    room = y + h - pad - cursor_y
    max_history = [room / 17, 0].max
    return if max_history <= 0

    text = @history.empty? ? 'No moves yet' : Notation.format(@history)
    color = @history.empty? ? Theme::FAINT : Theme::TEXT
    draw_wrapped(canvas, text, x + pad, cursor_y, columns, max_history, color, true)
  end

  def draw_wrapped(canvas, text, x, y, columns, max_lines, color, keep_tail)
    lines = UI.wrap(text, columns)
    lines = lines.last(max_lines) if keep_tail && lines.size > max_lines
    shown = [lines.size, max_lines].min
    index = 0
    while index < shown
      line = lines[index]
      if index == max_lines - 1 && lines.size > max_lines
        line = UI.ellipsis(canvas, line, columns * UI.mono_w,
                           Gfx::MONO)
      end
      canvas.text(x, y + (index * 17), line, color, Gfx::MONO)
      index += 1
    end
    y + (shown * 17)
  end

  def draw_controls(canvas)
    draw_face_headers(canvas) if turn_header_h > 0
    control = 0
    while control < CONTROL_COUNT
      x, y, w, h = control_rect(control)
      draw_control(canvas, control, x, y, w, h)
      control += 1
    end
  end

  def draw_face_headers(canvas)
    face = 0
    while face < 6
      x = margin + (face * (turn_column_w + turn_gap))
      y = turn_grid_top
      h = turn_header_h
      color = FACE_TURN_COLORS[face]
      canvas.rrect(x, y, turn_column_w, h, h >= 12 ? 4 : 2, color)
      if h >= 12
        text_color = [0, 3].include?(face) ? LABEL_DARK : LABEL_LIGHT
        canvas.text_center(x, y, turn_column_w, h, FACE_NAMES[face], text_color, Gfx::SMALL)
      end
      face += 1
    end
  end

  def draw_control(canvas, control, x, y, w, h)
    label = control_label(control)
    hot = @hot_control == control
    if control < TURN_CONTROLS
      draw_turn_control(canvas, control, x, y, w, h, label, hot)
    else
      primary = control == SCRAMBLE_CONTROL
      if h >= 22 && w >= 30
        canvas.button(x, y, w, h, label, hot: hot, primary: primary)
      else
        base = primary ? Theme.accent : Theme::PANEL
        color = hot ? Gfx.mix256(base, 0xFFFFFFFF, 31) : base
        radius = h >= 12 ? 4 : 2
        canvas.rrect(x, y, w, h, radius, color)
        canvas.text_center(x, y, w, h, label, Theme::TEXT, Gfx::SMALL)
      end
    end
    UI.focus_ring(canvas, x, y, w, h, 4) if @focus == control
  end

  def draw_turn_control(canvas, control, x, y, w, h, label, hot)
    accent = FACE_TURN_COLORS[control / 3]
    base = Theme::PANEL
    base = Gfx.mix256(base, 0xFFFFFFFF, 31) if hot
    base = Gfx.mix256(base, accent, 34)
    radius = if h >= 22
               6
             else
               (h >= 12 ? 4 : 2)
             end
    canvas.rrect(x, y, w, h, radius, base)
    canvas.rrect_line(x, y, w, h, radius, Gfx.mix256(Theme::BORDER, accent, 110))
    if h >= 10 && w >= 12
      stripe_w = h >= 18 ? 3 : 2
      canvas.rrect(x + 1, y + 2, stripe_w, h - 4, 1, accent)
    end
    canvas.text_center(x, y, w, h, label, Theme::TEXT, h >= 20 ? Gfx::UI : Gfx::SMALL)
  end

  def draw_footer(canvas)
    hint = 'U D L R F B turn • Shift inverse • Alt half • S scramble • N reset'
    UI.text_fit(canvas, margin, height - footer_h + 3, hint, width - (2 * margin), Theme::DIM, Gfx::SMALL)
  end
end
