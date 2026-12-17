# Tests of Rock Paper Scissors (apps/rock_paper_scissors.rb) on the host's Ruby:
#   ruby test/rock_paper_scissors_test.rb
# The rule tests mirror ldlt-umpire 0.1.3 (commit
# b4209a380f4143dd8d58ea401ad258f11056790c) without needing Cargo.
require 'minitest/autorun'

class App
  attr_accessor :window

  def initialize = nil
  def invalidate = nil
  def initial_size = [640, 420]
  def width = @window ? @window.cw : initial_size[0]
  def height = @window ? @window.ch : initial_size[1]
end

module Theme
  WINDOW = 0xFF14151C
  PANEL = 0xFF22232E
  FIELD = 0xFF181922
  BORDER = 0xFF30323F
  TEXT = 0xFFE5E7EB
  DIM = 0xFF9CA3AF
  YELLOW = 0xFFFBBF24
  GREEN = 0xFF34D399
  BLUE = 0xFF60A5FA
  ORANGE = 0xFFFF8A3D

  def self.accent = 0xFFE11D48
end

module Gfx
  SMALL = 0
  UI = 1
  BOLD = 2
  TITLE = 3

  def self.mix(from, _to, _amount) = from
end

module UI
  def self.inside?(rect, x, y)
    x >= rect[0] && y >= rect[1] && x < rect[0] + rect[2] && y < rect[1] + rect[3]
  end

  def self.text_fit(canvas, x, y, text, room, color, font = Gfx::UI)
    canvas.text(x, y, text, color, font, room)
  end

  def self.scrollbar(_canvas, _x, _y, _w, _h, _first, _shown, _total); end
  def self.focus_ring(_canvas, _x, _y, _w, _h, _radius); end
end

class FakeCanvas
  attr_reader :calls

  def initialize
    @calls = []
  end

  def clear(color) = @calls << [:clear, color]
  def fill(x, y, w, h, color) = @calls << [:fill, x, y, w, h, color]
  def rrect(x, y, w, h, r, color) = @calls << [:rrect, x, y, w, h, r, color]
  def rrect_line(x, y, w, h, r, color) = @calls << [:rrect_line, x, y, w, h, r, color]
  def circle(cx, cy, r, color) = @calls << [:circle, cx, cy, r, color]
  def line(x0, y0, x1, y1, color) = @calls << [:line, x0, y0, x1, y1, color]
  def tri(x0, y0, x1, y1, x2, y2, color) = @calls << [:tri, x0, y0, x1, y1, x2, y2, color]

  def text(x, y, str, color, font = Gfx::UI, room = nil)
    @calls << [:text, x, y, str, color, font, room]
    x + text_w(str, font)
  end

  def text_w(str, _font) = str.length * 7

  def text_center(x, y, w, h, str, color, font = Gfx::UI)
    @calls << [:text_center, x, y, w, h, str, color, font]
  end

  def button(x, y, w, h, label, hot: false, primary: false)
    @calls << [:button, x, y, w, h, label, hot, primary]
  end
end

module Port
  @ticks = 0

  def self.ticks = @ticks

  def self.ticks=(value)
    @ticks = value
  end
end

require_relative '../apps/rock_paper_scissors'

class RockPaperScissorsTest < Minitest::Test
  M = RpsMove
  O = RpsOutcome
  R = RpsReject
  S = RpsState
  KeyStub = Struct.new(:name, :char, :shift, :ctrl, :alt)
  MouseStub = Struct.new(:kind, :x, :y, :button, :wheel)

  def setup
    @authority = RpsAuthority.new
  end

  def started_rps(players = 1)
    app = RockPaperScissors.new
    app.start_game(players)
    app
  end

  def key(name, char = name)
    KeyStub.new(name, char, false, false, false)
  end

  def state_fields(state)
    [state.phase, state.round, state.rounds, state.seed, state.wins, state.losses,
     state.draws, RpsBits.hex(state.commitment), state.moves_this_round]
  end

  def journal_fields(authority)
    authority.journal.entries.map { |entry| [entry.seq, entry.event] }
  end

  # ---- moves, outcomes, hashing and AI ----

  def test_move_helpers_and_outcome_table
    assert_equal 'R', M.as_char(M::ROCK)
    assert_equal 'P', M.as_char(M::PAPER)
    assert_equal 'S', M.as_char(M::SCISSORS)
    assert_equal M::ROCK, M.parse('R')
    assert_equal M::ROCK, M.parse('r')
    assert_equal M::PAPER, M.parse('p')
    assert_equal M::SCISSORS, M.parse('S')
    assert_nil M.parse('x')
    assert M.valid?(M::ROCK)
    refute M.valid?(9)
    assert M.beats?(M::ROCK, M::SCISSORS)
    assert M.beats?(M::SCISSORS, M::PAPER)
    assert M.beats?(M::PAPER, M::ROCK)
    refute M.beats?(M::ROCK, M::PAPER)
    assert_equal O::WIN, O.for_moves(M::ROCK, M::SCISSORS)
    assert_equal O::LOSS, O.for_moves(M::ROCK, M::PAPER)
    assert_equal O::DRAW, O.for_moves(M::SCISSORS, M::SCISSORS)
    assert_equal 'WIN', O.as_str(O::WIN)
    assert_equal 'LOSS', O.as_str(O::LOSS)
    assert_equal 'DRAW', O.as_str(O::DRAW)
  end

  def test_fnv_known_vectors_and_u64_wrapping
    assert_equal '0xcbf29ce484222325', RpsBits.hex(RpsFnv1a64.of(''))
    assert_equal '0xaf63dc4c8601ec8c', RpsBits.hex(RpsFnv1a64.of('a'))
    assert_equal '0x85944171f73967e8', RpsBits.hex(RpsFnv1a64.of('foobar'))
    max = RpsBits.from_words(0xFFFFFFFF, 0xFFFFFFFF)
    assert_equal(-1, max)
    assert_equal '18446744073709551615', RpsBits.decimal(max)
    assert_equal '0xffffffffffffffff', RpsBits.hex(max)
    assert_equal '0x0000000000000000', RpsBits.hex(RpsBits.add(max, 1))
    assert_equal '0x0000000000000001', RpsBits.hex(RpsBits.mul(max, max))
    assert_equal 0xFFFFFFFF, RpsBits.shr(max, 32)
  end

  def test_ai_is_deterministic_seeded_and_coordinate_addressed
    moves = (1..5).map { |round| RpsAi.move(42, round) }
    assert_equal [M::PAPER, M::ROCK, M::SCISSORS, M::PAPER, M::PAPER], moves
    assert_equal M::ROCK, RpsAi.move(0, 0)
    again = (1..5).map { |round| RpsAi.move(42, round) }
    assert_equal moves, again
    assert_equal '0xbdd732262feb6e95', RpsBits.hex(RpsAi.splitmix64(42))
    assert_equal M::PAPER, RpsAi.move(-1, 1)
    refute_equal RpsAi.move(42, 1), RpsAi.move(43, 1)
  end

  def test_contract_manifest_and_fingerprint
    assert_equal 2, RpsContract::ABI_VERSION
    assert_includes RpsContract::MANIFEST, 'abi umpire-rps 2'
    assert_includes RpsContract::MANIFEST, 'journal cap=32'
    assert_includes RpsContract::MANIFEST, 'snapshot v2'
    assert_equal '0xa8ec5f7fa4396751', RpsBits.hex(RpsContract.fingerprint)
  end

  # ---- state, match and rejections ----

  def test_initial_state_fields_and_hash
    state = S.new
    assert_equal S::IDLE, state.phase
    assert_equal 0, state.round
    assert_equal 5, state.rounds
    assert_equal 0, state.seed
    assert_equal [0, 0, 0], [state.wins, state.losses, state.draws]
    assert_equal 0, state.moves_this_round
    assert_equal '0xcbf29ce484222325', RpsBits.hex(state.hash)
  end

  def test_full_match_is_deterministic_with_stable_hash
    moves = [M::ROCK, M::PAPER, M::SCISSORS, M::ROCK, M::PAPER]
    first = RpsAuthority.replay(42, 5, moves)
    second = RpsAuthority.replay(42, 5, moves)
    assert_equal state_fields(first.state), state_fields(second.state)
    assert_equal journal_fields(first), journal_fields(second)
    assert_equal '0x48f2082f6ae60e09', RpsBits.hex(first.state.hash)
    assert_equal S::MATCH_OVER, first.state.phase
    assert_equal 5, first.state.round
    assert_equal 1, first.state.moves_this_round
    assert_equal [1, 2, 2], [first.state.wins, first.state.losses, first.state.draws]
    assert_equal 17, first.journal.len
    final = first.journal.get(16).event
    assert_equal RpsEvent::MATCH_OVER, final['event']
    assert_equal first.state.hash, final['hash']
  end

  def test_high_u64_seed_formatting_and_nine_round_match
    authority = RpsAuthority.replay(-1, 9, [M::ROCK, M::PAPER, M::SCISSORS] * 3)
    first = authority.journal.get(0).event
    assert_equal '{"event":"match_started","seed":18446744073709551615,"rounds":9}',
                 RpsEvent.json(first)
    assert_equal '0xa4a7811d79193b06', RpsBits.hex(authority.state.hash)
    assert_equal [1, 4, 4], [authority.state.wins, authority.state.losses, authority.state.draws]
    final = authority.journal.get(authority.journal.len - 1).event
    assert_includes RpsEvent.json(final), '"hash":"0xa4a7811d79193b06"'
  end

  def test_canonical_event_json_and_journal_lines
    assert_equal '{"event":"match_started","seed":42,"rounds":5}',
                 RpsEvent.json(RpsEvent.match_started(42, 5))
    assert_equal '{"event":"move_accepted","round":1,"move":"R"}',
                 RpsEvent.json(RpsEvent.move_accepted(1, M::ROCK))
    assert_equal '{"event":"ai_moved","round":1,"move":"P"}',
                 RpsEvent.json(RpsEvent.ai_moved(1, M::PAPER))
    assert_equal '{"event":"round_resolved","round":1,"result":"LOSS","wins":0,"losses":1,"draws":0}',
                 RpsEvent.json(RpsEvent.round_resolved(1, O::LOSS, 0, 1, 0))
    assert_equal '{"event":"match_over","wins":1,"losses":3,"draws":1,"hash":"0x0123456789abcdef"}',
                 RpsEvent.json(RpsEvent.match_over(1, 3, 1, 0x0123456789abcdef))
    assert_equal '{"event":"match_over","wins":0,"losses":0,"draws":0,"hash":"0x0000000000000001"}',
                 RpsEvent.json(RpsEvent.match_over(0, 0, 0, 1))
    assert_equal '{"event":"rejected","reason":"invalid_move"}',
                 RpsEvent.json(RpsEvent.rejected(R::INVALID_MOVE))
    warn_event = RpsEvent.rejected(R::NO_MATCH)
    assert_equal 'warn', RpsEvent.level(warn_event)
    assert_equal 'info', RpsEvent.level(RpsEvent.match_started(1, 5))
    refute RpsEvent.committed?(warn_event)
    refute RpsEvent.committed?(RpsEvent.match_over(0, 0, 0, 0))
    assert RpsEvent.committed?(RpsEvent.move_accepted(1, M::ROCK))
    entry = RpsJournalEntry.new(5, warn_event)
    assert_equal '{"seq":5,"level":"warn","event":{"event":"rejected","reason":"no_match"}}',
                 RpsEvent.journal_line(entry)
  end

  def test_commitment_matches_independent_rehash
    authority = RpsAuthority.replay(42, 5, [M::ROCK, M::PAPER, M::SCISSORS, M::ROCK, M::PAPER])
    events = authority.journal.entries.map(&:event)
    hash = RpsFnv1a64.new
    events.each do |event|
      next unless RpsEvent.committed?(event)

      hash.write(RpsEvent.json(event))
      hash.write("\n")
    end
    assert_equal authority.state.hash, hash.finish
    assert_equal hash.finish, events.last['hash']
  end

  def test_score_and_events_track_each_round
    state = S.new
    state.apply(RpsIntent.new_match(123, 5))
    player_moves = [M::ROCK, M::PAPER, M::SCISSORS, M::ROCK, M::PAPER]
    wins = losses = draws = 0
    player_moves.each_with_index do |player, index|
      round = index + 1
      ai = RpsAi.move(123, round)
      outcome = O.for_moves(player, ai)
      wins += 1 if outcome == O::WIN
      losses += 1 if outcome == O::LOSS
      draws += 1 if outcome == O::DRAW
      log = state.apply(RpsIntent.play_move(player))
      assert_equal RpsEvent.move_accepted(round, player), log[0]
      assert_equal RpsEvent.ai_moved(round, ai), log[1]
      assert_equal RpsEvent.round_resolved(round, outcome, wins, losses, draws), log[2]
      assert_equal [wins, losses, draws], [state.wins, state.losses, state.draws]
    end
  end

  def test_rejections_leave_state_unchanged
    before = state_fields(@authority.state)
    log = @authority.apply(RpsIntent.play_move(M::ROCK))
    assert_equal [RpsEvent.rejected(R::NO_MATCH)], log
    assert_equal before, state_fields(@authority.state)

    [0, 10].each do |rounds|
      before = state_fields(@authority.state)
      log = @authority.apply(RpsIntent.new_match(1, rounds))
      assert_equal [RpsEvent.rejected(R::BAD_ROUNDS)], log
      assert_equal before, state_fields(@authority.state)
    end
    @authority.apply(RpsIntent.new_match(5, 5))
    before = state_fields(@authority.state)
    @authority.apply(RpsIntent.new_match(1, 0))
    assert_equal before, state_fields(@authority.state)

    before = state_fields(@authority.state)
    assert_equal [RpsEvent.rejected(R::INVALID_MOVE)],
                 @authority.apply(RpsIntent.play_move(9))
    assert_equal before, state_fields(@authority.state)

    latched = S.new
    latched.phase = S::PLAYING
    latched.round = 2
    latched.rounds = 5
    latched.seed = 5
    latched.moves_this_round = 1
    before = state_fields(latched)
    assert_equal [RpsEvent.rejected(R::OUT_OF_TURN)],
                 latched.apply(RpsIntent.play_move(M::PAPER))
    assert_equal before, state_fields(latched)

    state = @authority.state
    5.times { state.apply(RpsIntent.play_move(M::ROCK)) }
    before = state_fields(state)
    assert_equal [RpsEvent.rejected(R::MATCH_OVER)],
                 state.apply(RpsIntent.play_move(M::PAPER))
    assert_equal before, state_fields(state)
  end

  def test_new_match_reinitialises_and_reset_returns_to_idle
    state = S.new
    state.apply(RpsIntent.new_match(1, 3))
    state.apply(RpsIntent.play_move(M::ROCK))
    state.apply(RpsIntent.play_move(M::PAPER))
    log = state.apply(RpsIntent.new_match(2, 2))
    assert_equal [RpsEvent.match_started(2, 2)], log
    assert_equal S::PLAYING, state.phase
    assert_equal [1, 2, 2, 0], [state.round, state.rounds, state.seed, state.moves_this_round]
    assert_equal [0, 0, 0], [state.wins, state.losses, state.draws]

    log = state.apply(RpsIntent.reset)
    assert_empty log
    assert_equal S::IDLE, state.phase
    assert_equal [0, 5, 0, 0, 0], [state.round, state.rounds, state.wins, state.losses, state.draws]
    assert_equal 0, state.moves_this_round
    assert_equal 2, state.seed
    assert_equal '0xcbf29ce484222325', RpsBits.hex(state.hash)
  end

  def test_snapshot_restore_continues_same_suffix
    state = S.new
    state.apply(RpsIntent.new_match(99, 5))
    state.apply(RpsIntent.play_move(M::ROCK))
    state.apply(RpsIntent.play_move(M::PAPER))
    snapshot = state.snapshot
    restored = S.new.restore(snapshot)
    assert_equal state_fields(snapshot), state_fields(restored)
    suffix = [M::SCISSORS, M::ROCK, M::PAPER]
    original_events = suffix.flat_map { |move| state.apply(RpsIntent.play_move(move)) }
    restored_events = suffix.flat_map { |move| restored.apply(RpsIntent.play_move(move)) }
    assert_equal original_events, restored_events
    assert_equal state_fields(state), state_fields(restored)
    assert_equal S::MATCH_OVER, state.phase
  end

  # ---- authority and journal ----

  def test_authority_journals_events_in_order
    assert_empty @authority.journal.entries
    log = @authority.apply(RpsIntent.new_match(42, 5))
    assert_equal [RpsEvent.match_started(42, 5)], log
    assert_equal [0, log[0]], [@authority.journal.get(0).seq, @authority.journal.get(0).event]
    log = @authority.apply(RpsIntent.play_move(M::ROCK))
    assert_equal 4, @authority.journal.len
    log.each_with_index do |event, offset|
      entry = @authority.journal.get(1 + offset)
      assert_equal [1 + offset, event], [entry.seq, entry.event]
    end
    assert_equal 4, @authority.journal.next_seq
  end

  def test_recording_rejections_and_clearing_journal_do_not_change_hash
    @authority.apply(RpsIntent.new_match(42, 5))
    5.times { @authority.apply(RpsIntent.play_move(M::ROCK)) }
    assert_equal 17, @authority.journal.len
    hash = @authority.state.hash
    @authority.record(RpsEvent.rejected(R::INVALID_MOVE))
    assert_equal 18, @authority.journal.len
    assert_equal 'warn', RpsEvent.level(@authority.journal.get(17).event)
    assert_equal hash, @authority.state.hash
    @authority.journal.clear
    assert_equal hash, @authority.state.hash
    @authority.apply(RpsIntent.play_move(M::ROCK))
    assert_equal 1, @authority.journal.len
    assert_equal R::MATCH_OVER, @authority.journal.get(0).event['reason']
  end

  def test_authority_reset_and_from_parts_preserve_observer_history
    @authority.apply(RpsIntent.new_match(7, 5))
    @authority.apply(RpsIntent.play_move(M::ROCK))
    assert_equal 4, @authority.journal.len
    log = @authority.apply(RpsIntent.reset)
    assert_empty log
    assert_equal S::IDLE, @authority.state.phase
    assert_equal '0xcbf29ce484222325', RpsBits.hex(@authority.state.hash)
    assert @authority.journal.empty?
    assert_equal [0, 0], [@authority.journal.dropped, @authority.journal.next_seq]

    @authority.apply(RpsIntent.new_match(1, 5))
    @authority.record(RpsEvent.rejected(R::INVALID_MOVE))
    copy = RpsAuthority.from_parts(@authority.state.snapshot, @authority.journal)
    assert_equal state_fields(@authority.state), state_fields(copy.state)
    assert_equal journal_fields(@authority), journal_fields(copy)
    assert_equal 'warn', RpsEvent.level(copy.journal.get(1).event)
    copy.reset
    assert_equal S::IDLE, copy.state.phase
    assert copy.journal.empty?
  end

  def test_journal_ring_clear_and_from_events
    journal = RpsEventJournal.new
    assert journal.empty?
    assert_equal [0, 0, 0], [journal.len, journal.next_seq, journal.dropped]
    assert_nil journal.get(0)
    40.times do |index|
      journal.push(RpsEvent.move_accepted((index % 9) + 1, M::ROCK))
    end
    assert_equal [32, 40, 8], [journal.len, journal.next_seq, journal.dropped]
    assert_equal 8, journal.get(0).seq
    assert_equal 39, journal.get(31).seq
    assert_nil journal.get(32)
    assert_equal (8..39).to_a, journal.entries.map(&:seq)
    journal.clear
    assert_equal [0, 0, 0], [journal.len, journal.next_seq, journal.dropped]
    journal.push(RpsEvent.rejected(R::NO_MATCH))
    assert_equal 0, journal.get(0).seq

    events = (0..4).map { |index| RpsEvent.move_accepted((index % 9) + 1, M::ROCK) }
    rebuilt = RpsEventJournal.from_events(events, 10, 2)
    assert_equal [5, 10, 2], [rebuilt.len, rebuilt.next_seq, rebuilt.dropped]
    assert_equal [5, 6, 7, 8, 9], rebuilt.entries.map(&:seq)
    assert_equal events, rebuilt.entries.map(&:event)
    assert_nil RpsEventJournal.from_events(Array.new(33) { events[0] }, 33, 0)
    assert_nil RpsEventJournal.from_events(events, 4, 0)
    assert RpsEventJournal.from_events([], 0, 0)
  end

  # ---- app wiring ----

  def test_app_keys_focus_and_new_match
    app = started_rps
    assert_equal S::PLAYING, app.state.phase
    assert_equal [1, 5, 42], [app.state.round, app.state.rounds, app.state.seed]
    assert_equal 1, app.journal.len
    assert_equal 0, app.focus

    app.key(key('r'))
    assert_equal [2, 0, 1, 0], [app.state.round, app.state.wins, app.state.losses, app.state.draws]
    assert_equal 4, app.journal.len
    app.key(key('right'))
    assert_equal 1, app.focus
    app.key(key('enter'))
    assert_equal 3, app.state.round
    assert_equal [1, 1, 0], [app.state.wins, app.state.losses, app.state.draws]

    app.key(key('n'))
    assert_equal [1, 0, 0, 0], [app.state.round, app.state.wins, app.state.losses, app.state.draws]
    assert_equal 1, app.journal.len
  end

  def test_app_match_over_rejection_and_restart
    app = started_rps
    %w[r p s r p].each { |name| app.key(key(name)) }
    assert_equal S::MATCH_OVER, app.state.phase
    assert_equal 17, app.journal.len
    assert_equal '0x48f2082f6ae60e09', RpsBits.hex(app.state.hash)

    app.key(key('r'))
    assert_equal 18, app.journal.len
    assert_equal R::MATCH_OVER, app.journal.get(17).event['reason']
    assert_equal 'warn', RpsEvent.level(app.journal.get(17).event)
    assert_equal '0x48f2082f6ae60e09', RpsBits.hex(app.state.hash)
    app.key(key('n'))
    assert_equal 1, app.journal.len
    assert_equal S::PLAYING, app.state.phase
  end

  def test_app_windows_are_independent_and_draw_does_not_mutate
    first = started_rps
    second = started_rps
    first.key(key('p'))
    assert_equal 2, first.state.round
    assert_equal 1, second.state.round
    assert_equal 1, second.journal.len
    fields = state_fields(first.state)
    entries = journal_fields(first)
    [200, 120, 540, 500].each_slice(2) do |w, h|
      first.window = Struct.new(:cw, :ch).new(w, h)
      second.window = Struct.new(:cw, :ch).new(w, h)
      first.draw(FakeCanvas.new)
      second.draw(FakeCanvas.new)
    end
    assert_equal fields, state_fields(first.state)
    assert_equal entries, journal_fields(first)
    assert_equal 1, second.journal.len
    first.window = Struct.new(:cw, :ch).new(540, 500)
    first.mouse(MouseStub.new('move', 20, 100, 0, 0))
    assert_equal 0, first.instance_variable_get(:@hot)
    first.mouse(MouseStub.new('leave', -1, -1, 0, 0))
    assert_equal(-1, first.instance_variable_get(:@hot))
  end

  def test_app_reveal_animation_ticks_and_cancels
    Port.ticks = 100
    app = started_rps
    app.key(key('r'))
    assert app.reveal_animating?
    app.tick
    Port.ticks = 110
    assert app.reveal_animating?
    assert_operator app.reveal_ease, :>, 0.0
    assert_operator app.reveal_ease, :<, 1.0
    Port.ticks = 120
    refute app.reveal_animating?
    app.tick
    refute app.reveal_animating?

    Port.ticks = 200
    app.key(key('p'))
    assert app.reveal_animating?
    app.new_match
    refute app.reveal_animating?

    Port.ticks = 300
    app.key(key('s'))
    assert app.reveal_animating?
    app.closed
    refute app.reveal_animating?
  end

  def test_app_draws_icons_badges_and_animation_at_all_sizes
    Port.ticks = 100
    app = started_rps
    app.key(key('r'))
    app.key(key('p'))
    [[540, 500], [360, 320], [200, 120]].each do |w, h|
      app.window = Struct.new(:cw, :ch).new(w, h)
      canvas = FakeCanvas.new
      app.draw(canvas)
      assert_includes canvas.calls.map(&:first), :text_center
    end
  end

  def test_app_opens_start_screen_and_two_player_match_resolves
    app = RockPaperScissors.new
    assert app.start_open?
    app.draw(FakeCanvas.new)
    app.key(key('2', '2'))
    refute app.start_open?
    assert_equal RockPaperScissors::MODE_TWO_PLAYERS, app.mode
    assert_equal 1, app.state.round

    app.key(key('r'))
    assert_equal 1, app.state.round
    assert_equal 0, app.state.wins
    assert_equal 0, app.state.losses
    assert_includes app.instance_variable_get(:@message), 'Player 2'

    app.key(key('p'))
    assert_equal 2, app.state.round
    assert_equal [0, 1, 0], [app.state.wins, app.state.losses, app.state.draws]
    assert_equal RpsOutcome::LOSS, app.instance_variable_get(:@last_outcome)

    one = RockPaperScissors.new
    one.key(key('1', '1'))
    refute one.start_open?
    assert_equal RockPaperScissors::MODE_COMPUTER, one.mode
    assert_equal RpsState::PLAYING, one.state.phase
  end
end
