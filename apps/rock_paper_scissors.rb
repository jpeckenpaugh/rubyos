require_relative '../lib/start_screen'

# Rock Paper Scissors: a deterministic five-round match against the UMPIRE
# RPS-0 authority.
#
# The rules, deterministic AI, journal, wire encoding and contract below are
# ported from ldlt-umpire 0.1.3 in jpeckenpaugh/ldlt-games at commit
# b4209a380f4143dd8d58ea401ad258f11056790c:
# https://github.com/jpeckenpaugh/ldlt-games/tree/b4209a380f4143dd8d58ea401ad258f11056790c/crates/ldlt-umpire
# Copyright (c) 2026 Jarad Peckenpaugh. MIT License; see that crate's LICENSE.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

# Unsigned 64-bit helpers for Spinel's signed 64-bit Integers. Values are kept
# in two's-complement signed form; arithmetic wraps modulo 2**64.
module RpsBits
  MASK32 = 0xFFFFFFFF
  WORD = 4_294_967_296
  SIGN32 = 0x80000000

  def self.words(value)
    [(value >> 32) & MASK32, value & MASK32]
  end

  def self.from_words(high, low)
    signed_high = high >= SIGN32 ? high - WORD : high
    (signed_high * WORD) + low
  end

  def self.add(a, b)
    ahi, alo = words(a)
    bhi, blo = words(b)
    low_sum = alo + blo
    low = low_sum & MASK32
    carry = low_sum >> 32
    high = (ahi + bhi + carry) & MASK32
    from_words(high, low)
  end

  # Schoolbook 16-bit limb multiplication, keeping every intermediate well
  # inside Spinel's signed 64-bit range.
  def self.mul(a, b)
    a0 = a & 0xFFFF
    a1 = (a >> 16) & 0xFFFF
    a2 = (a >> 32) & 0xFFFF
    a3 = (a >> 48) & 0xFFFF
    b0 = b & 0xFFFF
    b1 = (b >> 16) & 0xFFFF
    b2 = (b >> 32) & 0xFFFF
    b3 = (b >> 48) & 0xFFFF
    limbs = mul_limbs(a0, a1, a2, a3, b0, b1, b2, b3)
    from_words(limbs[2] | (limbs[3] << 16), limbs[0] | (limbs[1] << 16))
  end

  def self.mul_limbs(a_low, a_one, a_two, a_high, b_low, b_one, b_two, b_high)
    p0 = a_low * b_low
    p1 = (a_low * b_one) + (a_one * b_low)
    p2 = (a_low * b_two) + (a_one * b_one) + (a_two * b_low)
    p3 = (a_low * b_high) + (a_one * b_two) + (a_two * b_one) + (a_high * b_low)
    r0 = p0 & 0xFFFF
    s1 = p1 + (p0 >> 16)
    r1 = s1 & 0xFFFF
    s2 = p2 + (s1 >> 16)
    r2 = s2 & 0xFFFF
    s3 = p3 + (s2 >> 16)
    [r0, r1, r2, s3 & 0xFFFF]
  end

  # Logical (unsigned) right shift.
  def self.shr(value, count)
    return value if count <= 0

    (value >> count) & ((1 << (64 - count)) - 1)
  end

  # Unsigned remainder modulo 3. 2**64 == 1 (mod 3).
  def self.mod3(value)
    value >= 0 ? value % 3 : ((value % 3) + 1) % 3
  end

  def self.hex(value)
    high, low = words(value)
    format('0x%08x%08x', high, low)
  end

  # Decimal form of the unsigned 64-bit value.
  def self.decimal(value)
    return value.to_s if value >= 0

    high, low = words(value)
    digits = +''
    while high != 0 || low != 0
      qhigh = high / 10
      current = ((high % 10) * WORD) + low
      digits = (current % 10).to_s + digits
      high = qhigh
      low = current / 10
    end
    digits
  end
end

# FNV-1a 64-bit hash.
class RpsFnv1a64
  OFFSET_BASIS = -3_750_763_034_362_895_579
  PRIME = 1_099_511_628_211

  attr_reader :state

  def initialize(state = OFFSET_BASIS)
    @state = state
  end

  def write(text)
    index = 0
    while index < text.bytesize
      @state = RpsBits.mul(@state ^ text.getbyte(index), PRIME)
      index += 1
    end
    self
  end

  def finish = @state

  def self.of(text)
    new.write(text).finish
  end
end

# Moves R/P/S, represented as 0, 1, 2 in canonical order.
class RpsMove
  ROCK = 0
  PAPER = 1
  SCISSORS = 2

  def self.as_char(move)
    case move
    when ROCK then 'R'
    when PAPER then 'P'
    when SCISSORS then 'S'
    else '?'
    end
  end

  def self.parse(char)
    case char
    when 'R', 'r' then ROCK
    when 'P', 'p' then PAPER
    when 'S', 's' then SCISSORS
    end
  end

  def self.valid?(move)
    [ROCK, PAPER, SCISSORS].include?(move)
  end

  def self.beats?(move, other)
    (move == ROCK && other == SCISSORS) ||
      (move == SCISSORS && other == PAPER) ||
      (move == PAPER && other == ROCK)
  end

  def self.label(move)
    case move
    when ROCK then 'Rock'
    when PAPER then 'Paper'
    when SCISSORS then 'Scissors'
    else 'Unknown'
    end
  end
end

class RpsOutcome
  WIN = 0
  LOSS = 1
  DRAW = 2

  def self.as_str(outcome)
    case outcome
    when WIN then 'WIN'
    when LOSS then 'LOSS'
    else 'DRAW'
    end
  end

  def self.word(outcome)
    case outcome
    when WIN then 'You win'
    when LOSS then 'You lose'
    else 'Draw'
    end
  end

  def self.for_moves(player, opponent)
    return WIN if RpsMove.beats?(player, opponent)
    return LOSS if RpsMove.beats?(opponent, player)

    DRAW
  end
end

class RpsReject
  INVALID_MOVE = 'invalid_move'.freeze
  OUT_OF_TURN = 'out_of_turn'.freeze
  MATCH_OVER = 'match_over'.freeze
  BAD_ROUNDS = 'bad_rounds'.freeze
  NO_MATCH = 'no_match'.freeze
end

# Seeded, coordinate-addressed AI: splitmix64(seed ^ round ^ purpose) % 3.
module RpsAi
  PURPOSE_RPS_AI = 5_931_332_377_829_269_297
  GAMMA = -7_046_029_254_386_353_131
  MIX1 = -4_658_895_280_553_007_687
  MIX2 = -7_723_592_293_110_705_685

  def self.splitmix64(input)
    z = RpsBits.add(input, GAMMA)
    z = RpsBits.mul(z ^ RpsBits.shr(z, 30), MIX1)
    z = RpsBits.mul(z ^ RpsBits.shr(z, 27), MIX2)
    z ^ RpsBits.shr(z, 31)
  end

  def self.move(seed, round)
    RpsBits.mod3(splitmix64(seed ^ round ^ PURPOSE_RPS_AI))
  end
end

# Canonical event hashes and their JSONL encoding. Event hashes use the same
# key names as the ABI wire format.
class RpsEvent
  MATCH_STARTED = 'match_started'.freeze
  MOVE_ACCEPTED = 'move_accepted'.freeze
  AI_MOVED = 'ai_moved'.freeze
  ROUND_RESOLVED = 'round_resolved'.freeze
  MATCH_OVER = 'match_over'.freeze
  REJECTED = 'rejected'.freeze

  def self.match_started(seed, rounds)
    { 'event' => MATCH_STARTED, 'seed' => seed, 'rounds' => rounds }
  end

  def self.move_accepted(round, move)
    { 'event' => MOVE_ACCEPTED, 'round' => round, 'move' => move }
  end

  def self.ai_moved(round, move)
    { 'event' => AI_MOVED, 'round' => round, 'move' => move }
  end

  def self.round_resolved(round, outcome, wins, losses, draws)
    { 'event' => ROUND_RESOLVED, 'round' => round, 'result' => outcome,
      'wins' => wins, 'losses' => losses, 'draws' => draws }
  end

  def self.match_over(wins, losses, draws, hash)
    { 'event' => MATCH_OVER, 'wins' => wins, 'losses' => losses,
      'draws' => draws, 'hash' => hash }
  end

  def self.rejected(reason)
    { 'event' => REJECTED, 'reason' => reason }
  end

  def self.committed?(event)
    kind = event['event']
    kind != REJECTED && kind != MATCH_OVER
  end

  def self.level(event)
    event['event'] == REJECTED ? 'warn' : 'info'
  end

  def self.json(event)
    case event['event']
    when MATCH_STARTED
      format('{"event":"match_started","seed":%s,"rounds":%d}',
             RpsBits.decimal(event['seed']), event['rounds'])
    when MOVE_ACCEPTED
      format('{"event":"move_accepted","round":%d,"move":"%s"}',
             event['round'], RpsMove.as_char(event['move']))
    when AI_MOVED
      format('{"event":"ai_moved","round":%d,"move":"%s"}',
             event['round'], RpsMove.as_char(event['move']))
    when ROUND_RESOLVED
      format('{"event":"round_resolved","round":%d,"result":"%s","wins":%d,"losses":%d,"draws":%d}',
             event['round'], RpsOutcome.as_str(event['result']),
             event['wins'], event['losses'], event['draws'])
    when MATCH_OVER
      format('{"event":"match_over","wins":%d,"losses":%d,"draws":%d,"hash":"%s"}',
             event['wins'], event['losses'], event['draws'], RpsBits.hex(event['hash']))
    else
      format('{"event":"rejected","reason":"%s"}', event['reason'])
    end
  end

  def self.journal_line(entry)
    format('{"seq":%d,"level":"%s","event":%s}',
           entry.seq, level(entry.event), json(entry.event))
  end
end

# One request to the authority.
class RpsIntent
  attr_reader :kind, :seed, :rounds, :move

  def self.new_match(seed, rounds = 5)
    new('new_match', seed, rounds, 0)
  end

  def self.play_move(move)
    new('play_move', 0, 0, move)
  end

  def self.reset
    new('reset', 0, 0, 0)
  end

  def initialize(kind, seed, rounds, move)
    @kind = kind
    @seed = seed
    @rounds = rounds
    @move = move
  end
end

# The pure game state: phase, round, rounds, seed, score, moves_this_round and
# the FNV-1a commitment. Rejections never mutate it.
class RpsState
  IDLE = 'idle'.freeze
  PLAYING = 'playing'.freeze
  MATCH_OVER = 'match_over'.freeze

  attr_accessor :phase, :round, :rounds, :seed, :wins, :losses, :draws,
                :commitment, :moves_this_round

  def initialize
    @phase = IDLE
    @round = 0
    @rounds = 5
    @seed = 0
    @wins = 0
    @losses = 0
    @draws = 0
    @commitment = RpsFnv1a64::OFFSET_BASIS
    @moves_this_round = 0
  end

  def snapshot
    copy = RpsState.new
    copy.restore(self)
    copy
  end

  def restore(other)
    @phase = other.phase
    @round = other.round
    @rounds = other.rounds
    @seed = other.seed
    @wins = other.wins
    @losses = other.losses
    @draws = other.draws
    @commitment = other.commitment
    @moves_this_round = other.moves_this_round
    self
  end

  def hash = @commitment

  def apply(intent)
    return apply_new_match(intent) if intent.kind == 'new_match'
    return apply_play_move(intent) if intent.kind == 'play_move'

    apply_reset
  end

  def apply_new_match(intent)
    events = []
    if intent.rounds < 1 || intent.rounds > 9
      events << RpsEvent.rejected(RpsReject::BAD_ROUNDS)
      return events
    end

    @phase = PLAYING
    @round = 1
    @rounds = intent.rounds
    @seed = intent.seed
    @wins = 0
    @losses = 0
    @draws = 0
    @moves_this_round = 0
    @commitment = RpsFnv1a64::OFFSET_BASIS
    commit(events, RpsEvent.match_started(intent.seed, intent.rounds))
    events
  end

  def apply_play_move(intent)
    events = []
    move = intent.move
    unless RpsMove.valid?(move)
      events << RpsEvent.rejected(RpsReject::INVALID_MOVE)
      return events
    end
    return idle_rejection(events) if @phase == IDLE

    events << RpsEvent.rejected(RpsReject::MATCH_OVER) if @phase == MATCH_OVER
    return events if @phase == MATCH_OVER
    return out_of_turn_rejection(events) if @moves_this_round != 0

    play_round(events, move)
    events
  end

  def apply_reset
    @phase = IDLE
    @round = 0
    @rounds = 5
    @wins = 0
    @losses = 0
    @draws = 0
    @moves_this_round = 0
    @commitment = RpsFnv1a64::OFFSET_BASIS
    []
  end

  def commit(events, event)
    if RpsEvent.committed?(event)
      digest = RpsFnv1a64.new(@commitment).write(RpsEvent.json(event)).write("\n")
      @commitment = digest.finish
    end
    events << event
  end

  private

  def idle_rejection(events)
    events << RpsEvent.rejected(RpsReject::NO_MATCH)
    events
  end

  def out_of_turn_rejection(events)
    events << RpsEvent.rejected(RpsReject::OUT_OF_TURN)
    events
  end

  def play_round(events, move)
    round = @round
    ai = RpsAi.move(@seed, round)
    outcome = RpsOutcome.for_moves(move, ai)
    count_score(outcome)
    @moves_this_round = 1
    commit(events, RpsEvent.move_accepted(round, move))
    commit(events, RpsEvent.ai_moved(round, ai))
    commit(events, RpsEvent.round_resolved(round, outcome, @wins, @losses, @draws))
    finish_round(events, round)
  end

  def count_score(outcome)
    @wins += 1 if outcome == RpsOutcome::WIN
    @losses += 1 if outcome == RpsOutcome::LOSS
    @draws += 1 if outcome == RpsOutcome::DRAW
  end

  def finish_round(events, round)
    if round >= @rounds
      @phase = MATCH_OVER
      events << RpsEvent.match_over(@wins, @losses, @draws, @commitment)
    else
      @round = round + 1
      @moves_this_round = 0
    end
  end
end

class RpsJournalEntry
  attr_reader :seq, :event

  def initialize(seq, event)
    @seq = seq
    @event = event
  end
end

# Bounded ring of the most recent emitted events, oldest retained first.
class RpsEventJournal
  CAP = 32

  attr_reader :entries, :next_seq, :dropped

  def initialize(entries = nil, next_seq = 0, dropped = 0)
    @entries = entries || []
    @next_seq = next_seq
    @dropped = dropped
  end

  def push(event)
    entry = RpsJournalEntry.new(@next_seq, event)
    if @entries.size == CAP
      @entries.shift
      @dropped = (@dropped + 1) & 0xFFFFFFFF
    end
    @entries << entry
    @next_seq = (@next_seq + 1) & 0xFFFFFFFF
    self
  end

  def len = @entries.size
  def empty? = @entries.empty?

  def get(index)
    index >= 0 && index < @entries.size ? @entries[index] : nil
  end

  def clear
    @entries = []
    @next_seq = 0
    @dropped = 0
    self
  end

  def self.from_events(events, next_seq, dropped)
    return nil if events.size > CAP || next_seq < events.size

    base = next_seq - events.size
    entries = []
    events.each_with_index do |event, index|
      entries << RpsJournalEntry.new(base + index, event)
    end
    new(entries, next_seq, dropped)
  end
end

# Authority = pure State + observer-only EventJournal.
class RpsAuthority
  attr_reader :state, :journal

  def initialize(state = RpsState.new, journal = RpsEventJournal.new)
    @state = state
    @journal = journal
  end

  def self.from_parts(state, journal)
    new(state, journal)
  end

  def self.replay(seed, rounds, moves)
    authority = new
    authority.apply(RpsIntent.new_match(seed, rounds))
    moves.each { |move| authority.apply(RpsIntent.play_move(move)) }
    authority
  end

  def apply(intent)
    log = @state.apply(intent)
    log.each { |event| @journal.push(event) }
    @journal.clear if intent.kind == 'reset'
    log
  end

  def record(event)
    @journal.push(event)
  end

  def reset
    apply(RpsIntent.reset)
  end
end

# The frozen ABI v2 declared shape and its FNV-1a fingerprint.
class RpsContract
  ABI_VERSION = 2
  MANIFEST = <<~TEXT.freeze
    abi umpire-rps 2
    authority umpire-core
    moves R P S
    actions new_match(seed:u64,rounds:u8) play_move(move:R|P|S) reset
    states idle playing match_over
    events match_started move_accepted ai_moved round_resolved match_over rejected
    rejections invalid_move out_of_turn match_over bad_rounds no_match
    ai splitmix64(seed^round^purpose_rps_ai)%3
    score wins losses draws
    commitment fnv1a64(json_event+LF; skips rejected and match_over)
    buffers in=4096 out=8192
    journal cap=32 seq=u32 labels=info warn diag
    journal commitment=excluded
    snapshot v2 journal=next_seq,dropped,entries<=32
  TEXT

  def self.fingerprint
    RpsFnv1a64.of(MANIFEST)
  end
end

# Canvas gesture icons for the three moves: rock, paper with a folded corner,
# and scissors with crossed blades and finger loops.
module RpsArt
  def self.stroke(canvas, x0, y0, x1, y1, thickness, color, offset_x, offset_y)
    t = thickness < 1 ? 1 : thickness
    t += 1 if t.even?
    half = t / 2
    offset = -half
    while offset <= half
      ox = offset_x * offset
      oy = offset_y * offset
      canvas.line(x0 + ox, y0 + oy, x1 + ox, y1 + oy, color)
      offset += 1
    end
    return if half < 1

    canvas.circle(x0, y0, half, color)
    canvas.circle(x1, y1, half, color)
  end

  def self.icon(canvas, move, cx, cy, size, color, fill)
    r = size / 2
    r = 4 if r < 4
    if move == RpsMove::ROCK
      draw_rock(canvas, cx, cy, r, color)
    elsif move == RpsMove::PAPER
      draw_paper(canvas, cx, cy, r, color, fill)
    else
      draw_scissors(canvas, cx, cy, r, color, fill)
    end
  end

  def self.draw_rock(canvas, cx, cy, r, color)
    light = Gfx.mix(color, 0xFFFFFFFF, 0.34)
    dark = Gfx.mix(color, 0xFF000000, 0.3)
    canvas.circle(cx, cy, r, color)
    canvas.tri(cx - ((r * 3) / 5), cy - (r / 5),
               cx - (r / 6), cy - ((r * 4) / 5),
               cx + (r / 2), cy - (r / 3), light)
    canvas.tri(cx + (r / 4), cy + (r / 4),
               cx + ((r * 4) / 5), cy,
               cx + (r / 2), cy + ((r * 3) / 5), dark)
    canvas.line(cx - (r / 2), cy + (r / 3), cx + (r / 4), cy + ((r * 4) / 5), dark)
  end

  def self.draw_paper(canvas, cx, cy, r, color, fill)
    left = cx - ((r * 3) / 5)
    right = cx + ((r * 3) / 5)
    top = cy - ((r * 4) / 5)
    bottom = cy + ((r * 4) / 5)
    fold = [(r * 3) / 5, 3].max
    canvas.rrect(left, top, right - left, bottom - top, [r / 5, 2].max, color)
    canvas.tri(right - fold, top - 1, right + 1, top - 1, right + 1, top + fold, fill)
    canvas.tri(right - fold, top, right, top + fold, right - fold, top + fold,
               Gfx.mix(color, 0xFFFFFFFF, 0.45))
    return if r < 8

    ink = Gfx.mix(color, 0xFF000000, 0.25)
    canvas.line(left + (r / 4), cy - (r / 5), right - (r / 3), cy - (r / 5), ink)
    canvas.line(left + (r / 4), cy + (r / 7), right - (r / 4), cy + (r / 7), ink)
  end

  def self.draw_scissors(canvas, cx, cy, r, color, fill)
    thickness = [(r / 4), 2].max
    lip = (r * 11) / 20
    canvas.line(cx - ((r * 3) / 4), cy - ((r * 4) / 5), cx + lip, cy + ((r * 3) / 5), color)
    canvas.line(cx + ((r * 3) / 4), cy - ((r * 4) / 5), cx - lip, cy + ((r * 3) / 5), color)
    loop_r = [(r * 3) / 10, 2].max
    draw_loop(canvas, cx + lip, cy + ((r * 3) / 5), loop_r, thickness, color, fill)
    draw_loop(canvas, cx - lip, cy + ((r * 3) / 5), loop_r, thickness, color, fill)
    canvas.circle(cx, cy, [r / 8, 1].max, Gfx.mix(color, 0xFF000000, 0.35))
  end

  def self.draw_loop(canvas, cx, cy, outer, thickness, color, fill)
    canvas.circle(cx, cy, outer, color)
    inner = outer - thickness
    canvas.circle(cx, cy, inner, fill) if inner >= 1
  end
end

# A simple local two-player match: Player 1 picks in secret, then Player 2
# picks, then the round resolves with the same RpsOutcome table as the AI
# match. It exposes the subset of RpsState the view needs.
class RpsTwoPlayerMatch
  attr_reader :phase, :round, :rounds, :wins, :losses, :draws, :journal,
              :pending_move, :last_round, :last_first, :last_second, :last_outcome

  def initialize
    @journal = RpsEventJournal.new
    @round = 1
    @rounds = 5
    @wins = 0
    @losses = 0
    @draws = 0
    @phase = RpsState::PLAYING
    @pending_move = -1
    @last_round = 0
    @last_first = -1
    @last_second = -1
    @last_outcome = -1
  end

  def start(seed, rounds)
    @round = 1
    @rounds = rounds
    @wins = 0
    @losses = 0
    @draws = 0
    @phase = RpsState::PLAYING
    @pending_move = -1
    @last_round = 0
    @last_first = -1
    @last_second = -1
    @last_outcome = -1
    @journal.clear
    @journal.push({ 'event' => RpsEvent::MATCH_STARTED, 'seed' => seed, 'rounds' => rounds })
  end

  def play_move(move)
    return :match_over if @phase == RpsState::MATCH_OVER
    return :invalid unless RpsMove.valid?(move)

    if @pending_move < 0
      @pending_move = move
      @journal.push({ 'event' => RpsEvent::MOVE_ACCEPTED, 'round' => @round, 'move' => move })
      return :first
    end

    first = @pending_move
    outcome = RpsOutcome.for_moves(first, move)
    @last_round = @round
    @last_first = first
    @last_second = move
    @last_outcome = outcome
    @journal.push({ 'event' => RpsEvent::AI_MOVED, 'round' => @round, 'move' => move })
    if outcome == RpsOutcome::WIN
      @wins += 1
    elsif outcome == RpsOutcome::LOSS
      @losses += 1
    else
      @draws += 1
    end
    @journal.push({ 'event' => RpsEvent::ROUND_RESOLVED, 'round' => @round,
                    'result' => outcome, 'wins' => @wins, 'losses' => @losses, 'draws' => @draws })
    @pending_move = -1
    if @round >= @rounds
      @phase = RpsState::MATCH_OVER
      @journal.push({ 'event' => RpsEvent::MATCH_OVER, 'wins' => @wins,
                      'losses' => @losses, 'draws' => @draws, 'hash' => 0 })
    else
      @round += 1
    end
    :resolved
  end
end

module RpsView
  MOVE_COUNT = 3
  MOVE_LETTERS = %w[R P S].freeze
  MOVE_NAMES = %w[Rock Paper Scissors].freeze
  MOVE_COLORS = [0xFFF59E0B, 0xFF4C9AFF, 0xFF38D6C4].freeze

  def player_one_label = @mode == RockPaperScissors::MODE_TWO_PLAYERS ? 'P1' : 'You'
  def player_two_label = @mode == RockPaperScissors::MODE_TWO_PLAYERS ? 'P2' : 'AI'

  def draw_header(canvas)
    if tiny?
      draw_tiny_header(canvas)
    elsif compact?
      draw_compact_header(canvas)
    else
      draw_normal_header(canvas)
    end
  end

  def draw_tiny_header(canvas)
    round = "R#{state.round}/#{state.rounds}"
    canvas.text(margin, margin - 1, round, Theme::TEXT, Gfx::SMALL)
    x = margin + canvas.text_w(round, Gfx::SMALL) + 5
    x += draw_progress_pills(canvas, x, margin + 4, :tiny) + 5
    right = width - margin
    right = draw_chip_right(canvas, right, 3, 12, "#{player_two_label} #{state.losses}", Theme::ORANGE) - 2
    right = draw_chip_right(canvas, right, 3, 12, "#{player_one_label} #{state.wins}", Theme::GREEN) - 2
    label = "D#{state.draws}"
    chip_w = canvas.text_w(label, Gfx::SMALL) + 8
    draw_chip_right(canvas, right, 3, 12, label, Theme::DIM) if right - chip_w >= x
  end

  def draw_compact_header(canvas)
    round = "Round #{state.round}/#{state.rounds}"
    canvas.text(margin, margin, round, Theme::TEXT, Gfx::BOLD)
    right = width - margin
    right = draw_chip_right(canvas, right, margin - 1, 16, "#{player_two_label} #{state.losses}", Theme::ORANGE) - 4
    right = draw_chip_right(canvas, right, margin - 1, 16, "#{player_one_label} #{state.wins}", Theme::GREEN) - 4
    draws = "D #{state.draws}"
    draws_w = canvas.text_w(draws, Gfx::SMALL) + 16
    title_end = margin + canvas.text_w(round, Gfx::BOLD)
    draw_chip_right(canvas, right, margin - 1, 16, draws, Theme::DIM) if right - draws_w >= title_end + 4
    pills_w = draw_progress_pills(canvas, margin, margin + 20, :compact)
    seed = "Seed #{@seed}  •  #{phase_word}"
    seed_x = margin + pills_w + 8
    UI.text_fit(canvas, seed_x, margin + 17, seed, width - margin - seed_x, Theme::DIM, Gfx::SMALL)
  end

  def draw_normal_header(canvas)
    canvas.text(margin, margin, "Round #{state.round} of #{state.rounds}", Theme::TEXT, Gfx::TITLE)
    right = width - margin
    right = draw_chip_right(canvas, right, margin + 4, 20, "Draws #{state.draws}", Theme::DIM) - 6
    right = draw_chip_right(canvas, right, margin + 4, 20, "#{player_two_label} #{state.losses}", Theme::ORANGE) - 6
    draw_chip_right(canvas, right, margin + 4, 20, "#{player_one_label} #{state.wins}", Theme::GREEN)
    pills_w = draw_progress_pills(canvas, margin, margin + 34, :normal)
    seed = "Seed #{@seed}  •  #{phase_word}"
    seed_x = margin + pills_w + 10
    UI.text_fit(canvas, seed_x, margin + 29, seed, width - margin - seed_x, Theme::DIM, Gfx::SMALL)
  end

  def draw_chip_right(canvas, right_x, y, h, label, color)
    w = canvas.text_w(label, Gfx::SMALL) + (h >= 16 ? 16 : 8)
    x = right_x - w
    fill = Gfx.mix(Theme::PANEL, color, 0.26)
    border = Gfx.mix(Theme::BORDER, color, 0.55)
    radius = h >= 16 ? h / 2 : 4
    canvas.rrect(x, y, w, h, radius, fill)
    canvas.rrect_line(x, y, w, h, radius, border)
    canvas.text_center(x, y, w, h, label, Theme::TEXT, Gfx::SMALL)
    x
  end

  def draw_progress_pills(canvas, x, y, style)
    case style
    when :tiny
      pill_w = 5
      pill_h = 4
      gap = 2
    when :compact
      pill_w = 14
      pill_h = 6
      gap = 5
    else
      pill_w = 18
      pill_h = 8
      gap = 5
    end
    rounds = state.rounds
    round = 1
    while round <= rounds
      canvas.rrect(x + ((round - 1) * (pill_w + gap)), y, pill_w, pill_h, pill_h / 2,
                   progress_pill_color(round))
      round += 1
    end
    (rounds * pill_w) + ((rounds - 1) * gap)
  end

  def progress_pill_color(round)
    result = @round_results[round]
    return Theme::GREEN if result == RpsOutcome::WIN
    return Theme::ORANGE if result == RpsOutcome::LOSS
    return Theme::DIM if result == RpsOutcome::DRAW
    return Theme::BLUE if state.phase != RpsState::MATCH_OVER && round == state.round

    Theme::BORDER
  end

  def phase_word
    return 'match over' if state.phase == RpsState::MATCH_OVER

    state.phase == RpsState::PLAYING ? 'playing' : 'idle'
  end

  def draw_moves(canvas)
    index = 0
    while index < MOVE_COUNT
      draw_move_button(canvas, index)
      index += 1
    end
  end

  def draw_move_button(canvas, index)
    x = move_button_x(index)
    y = move_top
    w = move_button_w
    h = move_h
    fill = Theme::PANEL
    fill = Gfx.mix(fill, 0xFFFFFFFF, 0.1) if @hot == index
    fill = Gfx.mix(fill, Theme.accent, 0.16) if @focus == index
    radius = h < 32 ? 6 : 10
    canvas.rrect(x, y, w, h, radius, fill)
    canvas.rrect_line(x, y, w, h, radius, Theme::BORDER)
    draw_move_content(canvas, index, x, y, w, h, fill)
    UI.focus_ring(canvas, x, y, w, h, radius) if @focus == index
  end

  def draw_move_content(canvas, index, x, y, w, h, fill)
    color = MOVE_COLORS[index]
    if h >= 48 && w >= 84
      draw_large_move(canvas, index, x, y, w, h, color, fill)
    elsif h >= 34 && w >= 58
      draw_compact_move(canvas, index, x, y, w, h, color, fill)
    else
      draw_tiny_move(canvas, index, x, y, w, h, color, fill)
    end
  end

  def draw_large_move(canvas, index, x, y, w, h, color, fill)
    icon = (h * 42 / 100).clamp(16, 30)
    RpsArt.icon(canvas, index, x + (w / 2), y + (h / 2) - 9, icon, color, fill)
    badge_x = x + 6
    badge_y = y + 5
    canvas.rrect(badge_x, badge_y, 14, 14, 4, Gfx.mix(fill, color, 0.25))
    canvas.text_center(badge_x, badge_y, 14, 14, MOVE_LETTERS[index], color, Gfx::SMALL)
    canvas.text_center(x, y + (h / 2) + 4, w, (h / 2) - 4, MOVE_NAMES[index], Theme::TEXT, Gfx::SMALL)
  end

  def draw_compact_move(canvas, index, x, y, w, h, color, fill)
    icon = [(h - 14), 18].max
    icon = 24 if icon > 24
    RpsArt.icon(canvas, index, x + 18, y + (h / 2), icon, color, fill)
    text_x = x + 34
    text_w = w - 38
    return if text_w <= 4

    UI.text_fit(canvas, text_x, y + 2, MOVE_NAMES[index], text_w, Theme::TEXT, Gfx::SMALL)
    canvas.text(text_x, y + 16, MOVE_LETTERS[index], color, Gfx::BOLD)
  end

  def draw_tiny_move(canvas, index, x, y, w, h, color, fill)
    icon = w < 72 ? 14 : [(h - 14), 12].max
    cx = w < 72 ? x + 11 : x + 13
    RpsArt.icon(canvas, index, cx, y + (h / 2), icon, color, fill)
    text_x = cx + 9
    text_w = x + w - text_x - 3
    if text_w < 18
      canvas.text_center(x, y, w, h, MOVE_LETTERS[index], color, Gfx::BOLD)
      return
    end
    UI.text_fit(canvas, text_x, y + 2, MOVE_NAMES[index], text_w, Theme::TEXT, Gfx::SMALL)
    canvas.text(text_x, y + 15, MOVE_LETTERS[index], color, Gfx::SMALL)
  end

  def draw_reveal(canvas)
    top = reveal_top
    height_px = reveal_h
    animating = reveal_animating?
    ease = animating ? reveal_ease : 1.0
    if tiny?
      slide = animating ? ((1.0 - ease) * 6).to_i : 0
      UI.text_fit(canvas, margin + slide, top, reveal_text, width - (2 * margin) - slide, reveal_color, Gfx::SMALL)
      return
    end
    fill = Theme::FIELD
    border = Theme::BORDER
    if @last_round > 0
      tint = outcome_tint
      flash = animating ? (0.24 * (1.0 - ease)) : 0.0
      fill = Gfx.mix(fill, tint, 0.16 + flash)
      border = Gfx.mix(border, tint, 0.45 + (animating ? (0.25 * (1.0 - ease)) : 0.0))
    end
    radius = compact? ? 8 : 10
    canvas.rrect(margin, top, width - (2 * margin), height_px, radius, fill)
    canvas.rrect_line(margin, top, width - (2 * margin), height_px, radius, border)
    slide = animating ? ((1.0 - ease) * 8).round : 0
    text_room = width - (2 * margin) - 20
    text_room = draw_reveal_icon(canvas, top, height_px, fill, ease, animating, text_room)
    font = compact? ? Gfx::UI : Gfx::BOLD
    y = compact? ? top + 4 : top + 6
    UI.text_fit(canvas, margin + 10 + slide, y, reveal_text, text_room, reveal_color, font)
    return if compact? || height_px < 42

    UI.text_fit(canvas, margin + 10 + slide, top + 28, reveal_detail, text_room, Theme::DIM, Gfx::SMALL)
  end

  def draw_reveal_icon(canvas, top, height_px, fill, ease, animating, room)
    return room unless !compact? && height_px >= 42 && @last_round > 0 && @last_ai >= 0 && width >= 360

    size = animating ? (26 * (0.6 + (0.4 * ease))).round : 26
    slide_x = animating ? ((1.0 - ease) * 14).round : 0
    cx = width - margin - 24 + slide_x
    cy = top + (height_px / 2)
    RpsArt.icon(canvas, @last_ai, cx, cy, size, MOVE_COLORS[@last_ai], fill)
    room - 42
  end

  def outcome_tint
    return Theme::GREEN if @last_outcome == RpsOutcome::WIN
    return Theme::ORANGE if @last_outcome == RpsOutcome::LOSS

    Theme::DIM
  end

  def reveal_text
    return @message unless @message.empty?
    return match_result_text if state.phase == RpsState::MATCH_OVER
    return last_round_text if @last_round > 0

    'Choose Rock, Paper, or Scissors.'
  end

  def reveal_detail
    return 'R / P / S play  •  N starts a new match with the same seed' unless @message.empty?
    if state.phase == RpsState::MATCH_OVER
      return "Final score: #{player_one_label} #{state.wins}, #{player_two_label} #{state.losses}, Draws #{state.draws}"
    end
    return last_round_text if @last_round > 0

    'Rock beats Scissors, Scissors beats Paper, Paper beats Rock.'
  end

  def last_round_text
    if @mode == RockPaperScissors::MODE_TWO_PLAYERS
      outcome = if @last_outcome == RpsOutcome::WIN
                  'Player 1 wins'
                elsif @last_outcome == RpsOutcome::LOSS
                  'Player 2 wins'
                else
                  'Draw'
                end
      return "P1 #{RpsMove.label(@last_move)} vs P2 #{RpsMove.label(@last_ai)} — #{outcome}"
    end
    "You #{RpsMove.label(@last_move)} vs AI #{RpsMove.label(@last_ai)} — #{RpsOutcome.word(@last_outcome)}"
  end

  def match_result_text
    if @mode == RockPaperScissors::MODE_TWO_PLAYERS
      if state.wins > state.losses
        "Match over — Player 1 wins! (#{state.wins}-#{state.losses}-#{state.draws})"
      elsif state.losses > state.wins
        "Match over — Player 2 wins! (#{state.wins}-#{state.losses}-#{state.draws})"
      else
        "Match over — draw (#{state.wins}-#{state.losses}-#{state.draws})"
      end
    elsif state.wins > state.losses
      "Match over — you win! (#{state.wins}-#{state.losses}-#{state.draws})"
    elsif state.losses > state.wins
      "Match over — AI wins (#{state.wins}-#{state.losses}-#{state.draws})"
    else
      "Match over — draw (#{state.wins}-#{state.losses}-#{state.draws})"
    end
  end

  def reveal_color
    return Theme::YELLOW unless @message.empty?
    return Theme::GREEN if state.phase == RpsState::MATCH_OVER && state.wins > state.losses
    return Theme::ORANGE if state.phase == RpsState::MATCH_OVER && state.losses > state.wins
    return Theme::DIM if state.phase == RpsState::MATCH_OVER
    return outcome_color if @last_round > 0

    Theme::TEXT
  end

  def outcome_color
    return Theme::GREEN if @last_outcome == RpsOutcome::WIN
    return Theme::ORANGE if @last_outcome == RpsOutcome::LOSS

    Theme::DIM
  end
end

class RockPaperScissors < App
  MODE_COMPUTER = 1
  MODE_TWO_PLAYERS = 2
  MOVE_COUNT = 3
  FOCUS_NEW = 3
  FOCUS_COUNT = 4
  DEFAULT_SEED = 42
  DEFAULT_ROUNDS = 5
  MOVE_LETTERS = %w[R P S].freeze
  MOVE_NAMES = %w[Rock Paper Scissors].freeze
  MOVE_COLORS = [0xFFF59E0B, 0xFF4C9AFF, 0xFF38D6C4].freeze
  REVEAL_TICKS = 20

  attr_reader :authority, :focus, :seed, :rounds, :mode

  include RpsView

  def title = 'Rock Paper Scissors'
  def icon_glyph = 'R'
  def icon_color = 0xFFE11D48
  def initial_size = [540, 500]

  def initialize
    super
    @seed = DEFAULT_SEED
    @rounds = DEFAULT_ROUNDS
    @authority = RpsAuthority.new
    @focus = 0
    @hot = -1
    @message = ''
    @last_round = 0
    @last_move = -1
    @last_ai = -1
    @last_outcome = -1
    @history_scroll = 0
    @reveal_active = false
    @reveal_started_at = 0
    @round_results = []
    @mode = MODE_COMPUTER
    @two = RpsTwoPlayerMatch.new
    @start = StartScreen.new(self, 'Five-round match')
    new_match
  end

  def start_open? = @start.open?

  def start_game(players)
    @mode = players == 2 ? MODE_TWO_PLAYERS : MODE_COMPUTER
    @start.close
    new_match
    invalidate
  end

  def state
    @mode == MODE_TWO_PLAYERS ? @two : @authority.state
  end

  def journal
    @mode == MODE_TWO_PLAYERS ? @two.journal : @authority.journal
  end

  # ---- actions ----

  def new_match
    if @mode == MODE_TWO_PLAYERS
      reset_round_visuals
      @two.start(@seed, @rounds)
      invalidate
      return
    end
    @authority.reset
    log = @authority.apply(RpsIntent.new_match(@seed, @rounds))
    if log.first && log.first['event'] == RpsEvent::REJECTED
      @message = rejection_text(log.first['reason'])
      invalidate
      return
    end
    reset_round_visuals
  end

  def reset_round_visuals
    clear_round_reveal
    clear_animations
    @round_results = []
    @message = ''
    @history_scroll = 0
    invalidate
  end

  def play_move(move)
    return if @start.open?

    if @mode == MODE_TWO_PLAYERS
      play_two_player_move(move)
      return
    end
    log = @authority.apply(RpsIntent.play_move(move))
    @history_scroll = 0 unless log.empty?
    log.each { |event| consume_event(event) }
    invalidate
  end

  def play_two_player_move(move)
    result = @two.play_move(move)
    @history_scroll = 0
    if result == :first
      @last_round = 0
      @last_move = -1
      @last_ai = -1
      @last_outcome = -1
      clear_animations
      @message = 'Player 1 has chosen  •  Player 2: choose a move'
    elsif result == :resolved
      @last_round = @two.last_round
      @last_move = @two.last_first
      @last_ai = @two.last_second
      @last_outcome = @two.last_outcome
      @round_results[@two.last_round] = @two.last_outcome
      @reveal_started_at = Port.ticks
      @reveal_active = true
      @message = ''
    else
      @message = 'The match is over. Press N for a new match.'
    end
    invalidate
  end

  def consume_event(event)
    case event['event']
    when RpsEvent::REJECTED
      @message = rejection_text(event['reason'])
    when RpsEvent::MOVE_ACCEPTED
      @last_round = event['round']
      @last_move = event['move']
      @message = ''
    when RpsEvent::AI_MOVED
      @last_ai = event['move']
    when RpsEvent::ROUND_RESOLVED
      @last_outcome = event['result']
      @round_results[event['round']] = event['result']
      @reveal_started_at = Port.ticks
      @reveal_active = true
    end
  end

  def clear_round_reveal
    @last_round = 0
    @last_move = -1
    @last_ai = -1
    @last_outcome = -1
  end

  def clear_animations
    @reveal_active = false
    @reveal_started_at = 0
  end

  def reveal_animating?
    @reveal_active && (Port.ticks - @reveal_started_at) < REVEAL_TICKS
  end

  def reveal_ease
    elapsed = Port.ticks - @reveal_started_at
    return 1.0 if elapsed >= REVEAL_TICKS || elapsed < 0

    progress = elapsed.to_f / REVEAL_TICKS
    1.0 - ((1.0 - progress) * (1.0 - progress))
  end

  def tick
    return if @start.open? || !@reveal_active

    clear_animations unless reveal_animating?
    invalidate
  end

  def closed = clear_animations

  def activate_focus
    return new_match if @focus == FOCUS_NEW

    play_move(@focus)
  end

  def cycle_focus(delta)
    @focus = (@focus + delta) % FOCUS_COUNT
    invalidate
  end

  # ---- events ----

  def key(event)
    if @start.open?
      @start.key(event)
      return
    end
    case event.name
    when 'left' then cycle_focus(-1)
    when 'right' then cycle_focus(1)
    when 'tab' then cycle_focus(event.shift ? -1 : 1)
    when 'up' then scroll_history?(1)
    when 'down' then scroll_history?(-1)
    when 'pgup' then scroll_history?(history_visible_lines)
    when 'pgdn' then scroll_history?(-history_visible_lines)
    when 'enter', 'space' then activate_focus
    when 'n' then new_match
    when 'r', '1' then play_move(RpsMove::ROCK)
    when 'p', '2' then play_move(RpsMove::PAPER)
    when 's', '3' then play_move(RpsMove::SCISSORS)
    end
    invalidate
  end

  def mouse(event)
    if @start.open?
      @start.mouse(event)
      return
    end
    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    if event.kind == 'wheel'
      invalidate if scroll_history?(-event.wheel)
      return
    end
    control = control_at(event.x, event.y)
    case event.kind
    when 'move' then hover(control)
    when 'down' then press(control)
    end
  end

  def hover(control)
    return if control == @hot

    @hot = control
    invalidate
  end

  def clear_hover
    return if @hot < 0

    @hot = -1
    invalidate
  end

  def press(control)
    return if control < 0

    @focus = control
    control == FOCUS_NEW ? new_match : play_move(control)
  end

  def resized(_width, _height) = invalidate

  def control_at(x, y)
    return FOCUS_NEW if UI.inside?([new_button_x, new_button_top, new_button_w, footer_button_h], x, y)

    index = 0
    while index < MOVE_COUNT
      return index if UI.inside?([move_button_x(index), move_top, move_button_w, move_h], x, y)

      index += 1
    end
    -1
  end

  def scroll_history?(delta)
    max = max_history_scroll
    before = @history_scroll
    @history_scroll = (@history_scroll + delta).clamp(0, max)
    @history_scroll != before
  end

  # ---- geometry ----

  def tiny? = width < 260 || height < 170
  def compact? = width < 420 || height < 360

  def margin
    return 4 if tiny?
    return 10 if compact?

    16
  end

  def gap
    return 2 if tiny?
    return 6 if compact?

    10
  end

  def header_h
    return 13 if tiny?
    return 34 if compact?

    58
  end

  def move_h
    return 30 if tiny?
    return 38 if compact?

    58
  end

  def reveal_h
    return 15 if tiny?
    return 26 if compact?

    46
  end

  def move_top = margin + header_h + gap
  def reveal_top = move_top + move_h + gap

  def footer_button_h
    return 22 if tiny?
    return 26 if compact?

    32
  end

  def footer_hint? = !tiny? && !compact?
  def new_button_top = height - margin - footer_button_h - (footer_hint? ? 20 : 0)
  def history_top = reveal_top + reveal_h + gap
  def history_bottom = new_button_top - gap

  def history_line_h
    return 14 if tiny?
    return 15 if compact?

    16
  end

  def history_visible_lines
    lines = (history_bottom - history_top - 8) / history_line_h
    lines < 0 ? 0 : lines
  end

  def max_history_scroll
    max = journal.entries.size - history_visible_lines
    max < 0 ? 0 : max
  end

  def move_gap
    return 4 if tiny?
    return 6 if compact?

    10
  end

  def move_button_w = (width - (2 * margin) - ((MOVE_COUNT - 1) * move_gap)) / MOVE_COUNT
  def move_button_x(index) = margin + ((move_button_w + move_gap) * index)

  def new_button_w
    room = width - (2 * margin)
    wanted = if tiny?
               108
             elsif compact?
               120
             else
               150
             end
    room < wanted ? room : wanted
  end

  def new_button_x = (width - new_button_w) / 2

  # ---- drawing ----

  def draw(canvas)
    if @start.open?
      @start.draw(canvas)
      return
    end
    canvas.clear(Theme::WINDOW)
    draw_header(canvas)
    draw_moves(canvas)
    draw_reveal(canvas)
    draw_history(canvas)
    draw_footer(canvas)
  end

  def draw_history(canvas)
    top = history_top
    height_px = history_bottom - top
    return if height_px < history_line_h

    canvas.rrect(margin, top, width - (2 * margin), height_px, 8, Theme::FIELD)
    canvas.rrect_line(margin, top, width - (2 * margin), height_px, 8, Theme::BORDER)
    entries = journal.entries
    if entries.empty?
      UI.text_fit(canvas, margin + 8, top + 4, 'No events yet.', width - (2 * margin) - 16, Theme::DIM, Gfx::SMALL)
      return
    end
    draw_journal_lines(canvas, entries, top, height_px)
  end

  def draw_journal_lines(canvas, entries, top, height_px)
    visible = history_visible_lines
    scroll = @history_scroll.clamp(0, max_history_scroll)
    first = entries.size - scroll - visible
    first = 0 if first < 0
    badge_w = history_line_h >= 15 ? 14 : 12
    badge_h = [history_line_h - 4, 8].max
    text_x = margin + 5 + badge_w + 4
    room = width - margin - 14 - text_x
    row = 0
    while row < visible && first + row < entries.size
      entry = entries[first + row]
      color = entry.event['event'] == RpsEvent::REJECTED ? Theme::YELLOW : Theme::TEXT
      y = top + 4 + (row * history_line_h)
      badge, badge_color = journal_badge(entry.event)
      draw_journal_badge(canvas, margin + 5, y + 1, badge_w, badge_h, badge, badge_color)
      text = "#{entry.seq}  #{history_summary(entry.event)}"
      UI.text_fit(canvas, text_x, y, text, room, color, Gfx::SMALL)
      row += 1
    end
    UI.scrollbar(canvas, margin, top, width - (2 * margin), height_px, scroll, visible, entries.size)
  end

  def draw_journal_badge(canvas, x, y, w, h, text, color)
    canvas.rrect(x, y, w, h, 3, Gfx.mix(Theme::FIELD, color, 0.32))
    canvas.text_center(x, y, w, h, text, Theme::TEXT, Gfx::SMALL)
  end

  def journal_badge(event)
    case event['event']
    when RpsEvent::ROUND_RESOLVED then outcome_badge(event['result'])
    when RpsEvent::MATCH_OVER then match_badge(event['wins'], event['losses'])
    when RpsEvent::MOVE_ACCEPTED then ['>', Theme::BLUE]
    when RpsEvent::AI_MOVED then ['<', Theme::YELLOW]
    when RpsEvent::REJECTED then ['!', Theme::YELLOW]
    else ['#', Theme::DIM]
    end
  end

  def outcome_badge(result)
    return ['W', Theme::GREEN] if result == RpsOutcome::WIN
    return ['L', Theme::ORANGE] if result == RpsOutcome::LOSS

    ['D', Theme::DIM]
  end

  def match_badge(wins, losses)
    return ['W', Theme::GREEN] if wins > losses
    return ['L', Theme::ORANGE] if losses > wins

    ['D', Theme::DIM]
  end

  def history_summary(event)
    case event['event']
    when RpsEvent::MATCH_STARTED
      "Match started: seed #{event['seed']}, #{event['rounds']} rounds"
    when RpsEvent::MOVE_ACCEPTED
      picker = @mode == RockPaperScissors::MODE_TWO_PLAYERS ? 'P1' : 'you'
      "Round #{event['round']}: #{picker} played #{RpsMove.label(event['move'])}"
    when RpsEvent::AI_MOVED
      picker = @mode == RockPaperScissors::MODE_TWO_PLAYERS ? 'P2' : 'AI'
      "Round #{event['round']}: #{picker} played #{RpsMove.label(event['move'])}"
    when RpsEvent::ROUND_RESOLVED
      score = "#{event['wins']}-#{event['losses']}-#{event['draws']}"
      "Round #{event['round']}: #{RpsOutcome.word(event['result'])} — #{score}"
    when RpsEvent::MATCH_OVER
      "Match over: #{event['wins']}-#{event['losses']}-#{event['draws']} #{RpsBits.hex(event['hash'])}"
    else
      "Rejected: #{rejection_text(event['reason']).downcase}"
    end
  end

  def rejection_text(reason)
    case reason
    when RpsReject::INVALID_MOVE then 'That move is not Rock, Paper, or Scissors.'
    when RpsReject::OUT_OF_TURN then 'One move per round: wait for the next round.'
    when RpsReject::MATCH_OVER then 'The match is over. Press N for a new match.'
    when RpsReject::BAD_ROUNDS then 'A match needs between 1 and 9 rounds.'
    else 'Start a new match first.'
    end
  end

  def draw_footer(canvas)
    y = new_button_top
    canvas.button(new_button_x, y, new_button_w, footer_button_h, 'New Match',
                  hot: @hot == FOCUS_NEW, primary: @focus == FOCUS_NEW)
    UI.focus_ring(canvas, new_button_x, y, new_button_w, footer_button_h, 7) if @focus == FOCUS_NEW
    draw_hint(canvas) if footer_hint?
  end

  def draw_hint(canvas)
    hint = 'R / P / S play  •  Arrows select  •  Enter  •  N new match'
    room = width - (2 * margin)
    hint_w = canvas.text_w(hint, Gfx::SMALL)
    if hint_w <= room
      canvas.text((width - hint_w) / 2, height - margin - 14, hint, Theme::DIM, Gfx::SMALL)
    else
      UI.text_fit(canvas, margin, height - margin - 14, hint, room, Theme::DIM, Gfx::SMALL)
    end
  end
end
