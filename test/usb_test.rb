# Tests of the USB drivers' arithmetic on the host's Ruby:
#   ruby test/usb_test.rb
# The rings run on memory kept in a Hash; the keyboard's scancodes go through
# the PS/2 decoder in lib/input.rb, as on the PC.
require 'minitest/autorun'

# memory, a clock that the tests move, and no PS/2 bytes
module HW
  @memory = Hash.new(0)
  @next_dma = 0x100000
  @ticks = 0

  class << self
    attr_accessor :ticks
  end

  def self.hw_ticks = @ticks
  def self.hw_key = -1

  def self.hw_dma(length)
    address = @next_dma
    @next_dma += (length + 4095) & ~4095
    address
  end

  def self.hw_poke32(address, value) = (@memory[address] = value & 0xFFFFFFFF)
  def self.hw_peek32(address) = @memory[address]

  def self.hw_poke64(address, value)
    hw_poke32(address, value & 0xFFFFFFFF)
    hw_poke32(address + 4, value >> 32)
  end
end

module Serial
  def self.log(_text) = nil
end

require_relative '../lib/input'
require_relative '../lib/usb/usb_memory'
require_relative '../lib/usb/xhci_rings'
require_relative '../lib/usb/usb_hid'

class UsbKeyboardTest < Minitest::Test
  def setup
    HW.ticks = 0
    @usb_keyboard = UsbKeyboard.new(nil)
    @keyboard = Keyboard.new
  end

  # the scancodes of one report, and the key presses they make
  def type(report)
    codes = []
    @usb_keyboard.report(report, codes)
    codes.each { |code| @keyboard.feed(code) }
    [codes, @keyboard.poll]
  end

  def test_a_key_is_pressed_and_released
    codes, events = type([0, 0, 0x04, 0, 0, 0, 0, 0])
    assert_equal [0x1E], codes
    assert_equal ['a'], events.map(&:char)
    codes, events = type([0, 0, 0, 0, 0, 0, 0, 0])
    assert_equal [0x9E], codes
    assert_empty events
  end

  def test_shift_makes_capitals_and_symbols
    _, events = type([0x02, 0, 0x04, 0x1E, 0, 0, 0, 0])
    assert_equal %w[A !], events.map(&:char)
    _, events = type([0x20, 0, 0x38, 0, 0, 0, 0, 0]) # right Shift, /
    assert_equal ['?'], events.map(&:char)
  end

  def test_ctrl_c_is_the_interrupt_key
    codes = []
    @usb_keyboard.report([0x01, 0, 0x06, 0, 0, 0, 0, 0], codes) # left Ctrl, c
    assert_equal [0x1D, 0x2E], codes
    codes.each { |code| @keyboard.feed(code) }
    assert @keyboard.interrupt_pressed?
  end

  def test_extended_keys_come_after_e0
    codes, events = type([0, 0, 0x52, 0, 0, 0, 0, 0])
    assert_equal [0xE0, 0x48], codes
    assert_equal ['up'], events.map(&:name)
    codes, = type([0x08, 0, 0, 0, 0, 0, 0, 0]) # the left logo key down, up released
    assert_equal [0xE0, 0x5B, 0xE0, 0x48 | 0x80], codes
  end

  def test_rollover_reports_are_ignored
    type([0, 0, 0x04, 0, 0, 0, 0, 0])
    codes, = type([0, 0, 1, 1, 1, 1, 1, 1])
    assert_empty codes
  end

  def test_a_held_key_repeats_after_half_a_second
    type([0, 0, 0x2A, 0, 0, 0, 0, 0]) # Backspace
    out = []
    HW.ticks = UsbKeyboard::REPEAT_DELAY - 1
    @usb_keyboard.repeat(out)
    assert_empty out
    HW.ticks = UsbKeyboard::REPEAT_DELAY
    @usb_keyboard.repeat(out)
    HW.ticks += UsbKeyboard::REPEAT_EVERY
    @usb_keyboard.repeat(out)
    assert_equal [0x0E, 0x0E], out
    type([0, 0, 0, 0, 0, 0, 0, 0])
    HW.ticks += 100
    @usb_keyboard.repeat(out)
    assert_equal [0x0E, 0x0E], out
  end

  def test_a_failed_transfer_stops_the_repeat
    type([0, 0, 0x04, 0, 0, 0, 0, 0])
    @usb_keyboard.report([], [])
    out = []
    HW.ticks = 1000
    @usb_keyboard.repeat(out)
    assert_empty out
  end
end

class UsbMouseTest < Minitest::Test
  def test_movement_is_signed_and_the_wheel_turned
    out = []
    UsbMouse.new(nil).report([0x01, 0xFF, 5, 1], out)
    UsbMouse.new(nil).report([0x02, 3, 0x80], out)
    assert_equal [[-1, 5, 1, -1], [3, -128, 2, 0]], out
  end
end

class XhciRingTest < Minitest::Test
  def test_the_ring_links_back_and_flips_its_cycle_bit
    ring = TrbRing.new
    first = ring.push(1, 2, 3, 0x400)
    assert_equal 0x401, HW.hw_peek32(first + 12) # cycle 1 on the first lap
    (TrbRing::TRBS - 2).times { ring.push(0, 0, 0, 0x400) }
    link = ring.base + ((TrbRing::TRBS - 1) * TrbRing::TRB_BYTES)
    assert_equal ring.base, HW.hw_peek32(link)
    assert_equal (TrbRing::LINK << 10) | TrbRing::TOGGLE_CYCLE | 1, HW.hw_peek32(link + 12)
    assert_equal ring.base, ring.enqueue_pointer # the second lap, cycle 0
    second = ring.push(0, 0, 0, 0x400)
    assert_equal first, second
    assert_equal 0x400, HW.hw_peek32(second + 12)
  end

  def test_events_are_taken_while_their_cycle_bit_matches
    events = EventRing.new
    refute events.waiting?
    HW.hw_poke32(events.base, 0x1000)
    HW.hw_poke32(events.base + 8, XhciEvent::SUCCESS << 24)
    HW.hw_poke32(events.base + 12, (XhciEvent::COMMAND_DONE << 10) | (5 << 24) | 1)
    assert events.waiting?
    event = events.take
    assert_equal XhciEvent::COMMAND_DONE, event.type
    assert_equal 5, event.slot
    assert_equal 0x1000, event.pointer
    assert event.ok?
    refute events.waiting?
    assert_equal events.base + 16, events.read_pointer
  end
end

class UsbMemoryTest < Minitest::Test
  def test_a_page_given_back_comes_again_zeroed
    page = UsbMemory.page
    HW.hw_poke32(page + 100, 7)
    UsbMemory.give_back(page)
    assert_equal page, UsbMemory.page
    assert_equal 0, HW.hw_peek32(page + 100)
    refute_equal page, UsbMemory.page
  end
end
