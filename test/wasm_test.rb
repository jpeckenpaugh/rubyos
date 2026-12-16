# Tests of the little WebAssembly interpreter on the host's Ruby:
#   ruby test/wasm_test.rb
# add.wasm and counter.wasm are Rust no_std functions, built by:
#   rustc --target wasm32-unknown-unknown -C panic=abort -C opt-level=s \
#     --crate-type cdylib -o add.wasm test/fixtures/add.rs
#   rustc --target wasm32-unknown-unknown -C panic=abort -C opt-level=s \
#     --crate-type cdylib -o counter.wasm test/fixtures/counter.rs
# ttt.wasm is the no_std wrapper in test/fixtures/ttt.rs around ldlt-ttt,
# built with Cargo for wasm32-unknown-unknown in release mode.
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

  def setup
    RubyOS.files = WasmTestFiles.new(
      'add.wasm' => FIXTURE, 'counter.wasm' => COUNTER, 'ttt.wasm' => TTT
    )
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
