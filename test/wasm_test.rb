# Tests of the little WebAssembly interpreter on the host's Ruby:
#   ruby test/wasm_test.rb
# add.wasm and counter.wasm are Rust no_std functions, built by:
#   rustc --target wasm32-unknown-unknown -C panic=abort -C opt-level=s \
#     --crate-type cdylib -o add.wasm test/fixtures/add.rs
#   rustc --target wasm32-unknown-unknown -C panic=abort -C opt-level=s \
#     --crate-type cdylib -o counter.wasm test/fixtures/counter.rs
# ttt.wasm and checkers.wasm are the no_std wrappers in test/fixtures/ttt.rs
# and checkers.rs around ldlt-ttt and ldlt-checkers, built with Cargo for
# wasm32-unknown-unknown in release mode.
require 'minitest/autorun'

# the files the interpreter reads, as FileStore gives them
class WasmTestFiles
  def initialize(files)
    @files = files
  end

  def exist?(name) = @files.key?(name)
  def read(name) = @files[name] || ''
end

module RubyOS
  class << self
    attr_accessor :files
  end
end

require_relative '../lib/wasm'

class WasmTest < Minitest::Test
  FIXTURE = File.binread(File.expand_path('fixtures/add.wasm', __dir__)).freeze
  COUNTER = File.binread(File.expand_path('fixtures/counter.wasm', __dir__)).freeze
  TTT = File.binread(File.expand_path('fixtures/ttt.wasm', __dir__)).freeze
  CHECKERS = File.binread(File.expand_path('fixtures/checkers.wasm', __dir__)).freeze

  def setup
    RubyOS.files = WasmTestFiles.new(
      'add.wasm' => FIXTURE, 'counter.wasm' => COUNTER, 'ttt.wasm' => TTT,
      'checkers.wasm' => CHECKERS
    )
  end

  def packed_move(from, to, captured = 0xFF, jump: false)
    from | (to << 8) | (captured << 16) | ((jump ? 1 : 0) << 24)
  end

  def checkers_legal_moves(game)
    Array.new(game.call('legal_count')) { |index| game.call('legal', index) }
  end

  def test_adds_two_integers
    wasm = Wasm.load('add.wasm')
    assert_equal 42, wasm.call('add', 20, 22)
  end

  def test_negative_and_wrapping_i32_arithmetic
    wasm = Wasm.load('add.wasm')
    assert_equal 0, wasm.call('add', -5, 5)
    assert_equal(-2_147_483_648, wasm.call('add', 2_147_483_647, 1))
    assert_equal(-2, wasm.call('add', -1, -1))
    assert_equal 42, wasm.call('add', (1 << 32) + 20, 22)
  end

  def test_counter_keeps_state_across_calls
    counter = Wasm.load('counter.wasm')
    assert_equal 0, counter.call('get')
    assert_equal 1, counter.call('increment')
    assert_equal 2, counter.call('increment')
    assert_equal 2, counter.call('get')
    assert_equal 0, counter.call('reset')
    assert_equal 0, counter.call('get')
  end

  def test_counter_instances_have_separate_memory
    first = Wasm.load('counter.wasm')
    second = Wasm.load('counter.wasm')
    assert_equal 1, first.call('increment')
    assert_equal 2, first.call('increment')
    assert_equal 0, second.call('get')
    assert_equal 1, second.call('increment')
    assert_equal 2, first.call('get')
    first.call('reset')
    assert_equal 1, second.call('get')
  end

  def test_ttt_complete_game
    game = Wasm.load('ttt.wasm')
    assert_equal 0, game.call('reset')
    assert_equal 0, game.call('place', 0) # X
    assert_equal 0, game.call('place', 3) # O
    assert_equal 0, game.call('place', 1) # X
    assert_equal 0, game.call('place', 4) # O
    assert_equal 0, game.call('place', 2) # X wins top row
    assert_equal 1, game.call('winner')
    assert_equal 1, game.call('cell', 0)
    assert_equal 2, game.call('cell', 3)
    assert_equal 0, game.call('cell', 8)
  end

  def test_ttt_rejects_illegal_moves_without_changing_state
    game = Wasm.load('ttt.wasm')
    game.call('reset')
    assert_equal 4, game.call('place', 9)
    assert_equal 4, game.call('place', -1)
    assert_equal 0, game.call('place', 0)
    assert_equal 5, game.call('place', 0)
    assert_equal 1, game.call('cell', 0)
    assert_equal 0, game.call('winner')
    assert_equal 0, game.call('place', 1) # rejected move did not use O's turn
    assert_equal 2, game.call('cell', 1)
  end

  def test_ttt_drawn_game
    game = Wasm.load('ttt.wasm')
    game.call('reset')
    # X O X / X O O / O X X
    [0, 1, 2, 4, 3, 5, 7, 6, 8].each { |square| assert_equal 0, game.call('place', square) }
    assert_equal 3, game.call('winner')
    assert_equal 1, game.call('place', 8)
    assert_equal 1, game.call('cell', 8)
  end

  def test_ttt_instances_are_isolated
    first = Wasm.load('ttt.wasm')
    second = Wasm.load('ttt.wasm')
    first.call('reset')
    second.call('reset')
    assert_equal 0, first.call('place', 0)
    assert_equal 1, first.call('cell', 0)
    assert_equal 0, second.call('cell', 0)
    assert_equal 0, second.call('place', 4)
    assert_equal 1, second.call('cell', 4)
    assert_equal 0, first.call('cell', 4)
    first.call('reset')
    assert_equal 1, second.call('cell', 4)
  end

  def test_checkers_initial_board_and_legal_moves
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('reset')
    assert_equal 1, game.call('turn')
    assert_equal 0, game.call('winner')
    assert_equal 0, game.call('move_count')
    assert_equal 0, game.call('half_moves')
    assert_equal(-1, game.call('must_continue'))
    assert_equal(-1, game.call('piece', 0))
    assert_equal 0, game.call('piece', 19)
    assert_equal 1, game.call('piece', 20)
    assert_equal 1, game.call('piece', 31)
    assert_equal 0, game.call('piece', 32)
    assert_equal 0, game.call('piece', -1)
    assert_equal 150_040_555, game.call('state_hash')
    assert_equal 7, game.call('legal_count')
    assert_equal(
      [
        packed_move(20, 16), packed_move(21, 16), packed_move(21, 17),
        packed_move(22, 17), packed_move(22, 18), packed_move(23, 18),
        packed_move(23, 19)
      ],
      checkers_legal_moves(game)
    )
    assert_equal(-1, game.call('legal', 7))
    assert_equal(-1, game.call('legal', -1))
  end

  def test_checkers_legal_transition_and_illegal_rejection
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('reset')
    assert_equal 0, game.call('apply', 20, 12)
    assert_equal 0, game.call('apply', 27, 23)
    assert_equal 1, game.call('apply', -1, 16)
    assert_equal 1, game.call('apply', 20, 32)
    assert_equal 1, game.call('turn')
    assert_equal 150_040_555, game.call('state_hash')
    assert_equal 3, game.call('apply', 20, 16)
    assert_equal(-1, game.call('turn'))
    assert_equal 1, game.call('move_count')
    assert_equal 0, game.call('half_moves')
    assert_equal 0, game.call('winner')
    assert_equal 1_524_181_545, game.call('state_hash')
    assert_equal 7, game.call('legal_count')
    assert_equal 3, game.call('apply', 8, 12)
    assert_equal 1, game.call('turn')
    assert_equal 2, game.call('move_count')
    assert_equal 0, game.call('piece', 20)
    assert_equal 1, game.call('piece', 16)
  end

  def test_checkers_mandatory_capture_and_multi_jump
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('scenario', 1)
    assert_equal 1, game.call('piece', 22)
    assert_equal 1, game.call('piece', 27)
    assert_equal(-1, game.call('piece', 17))
    assert_equal 1, game.call('legal_count')
    assert_equal packed_move(22, 13, 17, jump: true), game.call('legal', 0)
    assert_equal 0, game.call('apply', 27, 23) # step blocked by mandatory capture
    assert_equal 32_431_245, game.call('state_hash')
    assert_equal 7, game.call('apply', 22, 13)
    assert_equal 13, game.call('must_continue')
    assert_equal 1, game.call('turn')
    assert_equal 0, game.call('move_count')
    assert_equal 0, game.call('piece', 22)
    assert_equal 0, game.call('piece', 17)
    assert_equal 1, game.call('piece', 13)
    assert_equal 1, game.call('legal_count')
    assert_equal packed_move(13, 6, 9, jump: true), game.call('legal', 0)
    assert_equal 5, game.call('apply', 13, 6)
    assert_equal(-1, game.call('must_continue'))
    assert_equal(-1, game.call('turn'))
    assert_equal 1, game.call('move_count')
    assert_equal 1, game.call('winner')
    assert_equal 0, game.call('piece', 9)
    assert_equal 1, game.call('piece', 6)
    assert_equal 1, game.call('piece', 27)
    assert_equal 0, game.call('legal_count')
    assert_equal(-1_920_015_420, game.call('state_hash'))
    assert_equal 2, game.call('apply', 13, 6) # game already over
  end

  def test_checkers_crowning_jump_ends_turn
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('scenario', 2)
    assert_equal 1, game.call('legal_count')
    assert_equal packed_move(9, 0, 5, jump: true), game.call('legal', 0)
    assert_equal 6, game.call('apply', 9, 0)
    assert_equal(-1, game.call('turn'))
    assert_equal(-1, game.call('must_continue'))
    assert_equal 0, game.call('winner')
    assert_equal 1, game.call('move_count')
    assert_equal 2, game.call('piece', 0)
    assert_equal 0, game.call('piece', 5)
    assert_equal 0, game.call('piece', 9)
    assert_equal(-1, game.call('piece', 4))
    assert_equal(-1_461_732_102, game.call('state_hash'))
  end

  def test_checkers_ai_search_and_multi_jump_turn
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('scenario', 3)
    jump = packed_move(6, 15, 10, jump: true)
    assert_equal jump, game.call('ai_move', 0, 0)
    assert_equal jump, game.call('ai_move', 1, 0)
    assert_equal jump, game.call('ai_move', 2, 0)
    assert_equal 3, game.call('ai_turn', 1)
    hops = [0, 1, 2, 3, -1].map { |i| game.call('ai_hop', i) }
    assert_equal [6, 15, 22, -1, -1], hops
    assert_equal 1, game.call('ai_is_jump')
    assert_equal 1, game.call('turn')
    assert_equal(-1, game.call('must_continue'))
    assert_equal 0, game.call('winner')
    assert_equal 1, game.call('move_count')
    assert_equal 0, game.call('piece', 6)
    assert_equal 0, game.call('piece', 10)
    assert_equal 0, game.call('piece', 18)
    assert_equal(-1, game.call('piece', 22))
    assert_equal 1, game.call('piece', 31)
    assert_equal 774_106_667, game.call('state_hash')
  end

  def test_checkers_ai_determinism_and_full_turns
    game = Wasm.load('checkers.wasm')
    assert_equal 0, game.call('reset')
    easy = packed_move(20, 16)
    medium = packed_move(23, 18)
    assert_equal easy, game.call('ai_move', 0, 0)
    assert_equal easy, game.call('ai_move', 0, 0)
    assert_equal medium, game.call('ai_move', 1, 0)
    assert_equal medium, game.call('ai_move', 1, 0)
    assert_equal 150_040_555, game.call('state_hash')
    assert_equal 2, game.call('ai_turn', 0)
    hops = [0, 1].map { |i| game.call('ai_hop', i) }
    assert_equal [23, 18], hops
    assert_equal 0, game.call('ai_is_jump')
    assert_equal(-1, game.call('turn'))
    assert_equal(-1_782_407_905, game.call('state_hash'))
    assert_equal 2, game.call('ai_turn', 1)
    hops = [0, 1].map { |i| game.call('ai_hop', i) }
    assert_equal [9, 14], hops
    assert_equal 1, game.call('turn')
    assert_equal 2, game.call('move_count')
    assert_equal 1_457_102_851, game.call('state_hash')
    assert_equal 1, game.call('scenario', 99)
  end

  def test_checkers_finished_game_has_no_ai_move
    game = Wasm.load('checkers.wasm')
    game.call('scenario', 1)
    assert_equal 7, game.call('apply', 22, 13)
    assert_equal 5, game.call('apply', 13, 6)
    assert_equal 1, game.call('winner')
    assert_equal(-1, game.call('ai_move', 1, 0))
    assert_equal 0, game.call('ai_turn', 1)
    assert_equal(-1, game.call('ai_hop', 0))
    assert_equal 0, game.call('ai_is_jump')
    assert_equal(-1_920_015_420, game.call('state_hash'))
  end

  def test_checkers_instances_are_isolated
    first = Wasm.load('checkers.wasm')
    second = Wasm.load('checkers.wasm')
    first.call('reset')
    second.call('reset')
    assert_equal 0, first.call('scenario', 1)
    assert_equal 7, first.call('apply', 22, 13)
    assert_equal 13, first.call('must_continue')
    assert_equal 7, second.call('legal_count')
    assert_equal 1, second.call('piece', 22)
    assert_equal 0, second.call('apply', 22, 13)
    assert_equal 0, second.call('scenario', 3)
    assert_equal 7, second.call('apply', 6, 15)
    assert_equal 0, first.call('piece', 6)
    assert_equal 1, first.call('piece', 13)
  end

  def test_checkers_truncated_module_is_rejected
    error = assert_raises(Wasm::Error) { Wasm.new(CHECKERS.byteslice(0, 100)) }
    assert_includes error.message, 'unexpected end of wasm'
  end

  def test_wrong_argument_count
    error = assert_raises(Wasm::Error) { Wasm.load('add.wasm').call('add', 20) }
    assert_includes error.message, 'expects 2 arguments, got 1'
  end

  def test_non_integer_argument
    error = assert_raises(Wasm::Error) { Wasm.load('add.wasm').call('add', '20', 22) }
    assert_includes error.message, 'only Integer arguments are supported'
  end

  def test_unknown_export
    error = assert_raises(Wasm::Error) { Wasm.load('add.wasm').call('sub', 20, 22) }
    assert_includes error.message, 'no exported function named sub'
  end

  def test_missing_file
    error = assert_raises(Wasm::Error) { Wasm.load('missing.wasm') }
    assert_includes error.message, 'no file named missing.wasm'
  end

  def test_bad_header
    error = assert_raises(Wasm::Error) { Wasm.new('not wasm') }
    assert_includes error.message, 'not a WebAssembly module'
  end

  def test_truncated_module
    error = assert_raises(Wasm::Error) { Wasm.new(FIXTURE.byteslice(0, 30)) }
    assert_includes error.message, 'unexpected end of wasm'
  end

  def test_unsupported_instruction
    bytes = FIXTURE.b
    at = bytes.index("\x20\x01\x20\x00\x6A\x0B".b)
    bytes.setbyte(at + 4, 0x6D) # i32.add -> unsupported i32.div_s
    error = assert_raises(Wasm::Error) { Wasm.new(bytes) }
    assert_includes error.message, 'unsupported instruction 0x6D'
  end
end
