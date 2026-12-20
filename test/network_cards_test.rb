# Tests of the network card drivers that no emulator can run, on the host's
# Ruby:
#   ruby test/network_cards_test.rb
# HW is a pretend PC here: PCI configuration space with a bridge and a bus
# behind it, memory as a Hash, and a pretend card in it. The pretend
# RTL8168 behaves as Realtek's datasheet and Linux's r8169 say: it sends what
# the driver gives it and fills the receive ring. That checks the driver
# against what we believe of the card, not against a real one (QEMU tests the
# Intel cards; see docs/NETWORK.md).
require 'minitest/autorun'

module HW
  def self.ffi_func(*) = nil
end
require_relative '../lib/hw'
require_relative '../lib/network_card'
require_relative '../lib/rtl8139'
require_relative '../lib/e1000'
require_relative '../lib/rtl8169'

# A PC: PCI functions by number (bus * 256 + device * 8 + function), each a
# Hash of configuration words, memory, and cards whose registers sit in it.
class PretendPC
  attr_reader :functions, :cards

  def initialize
    @functions = {}
    @cards = []
    @memory = Hash.new(0)
    @next_dma = 0x10_0000
    @ticks = 0
    @address = 0
  end

  def add_function(number, words) = @functions[number] = words
  def add_card(card) = @cards << card

  # the clock runs on with every look at it, so a wait for a card that never
  # answers ends
  def ticks = @ticks += 1

  def config_address(value) = @address = value

  def config_read
    words = @functions[(@address >> 8) & 0xFFFF]
    words ? words.fetch(@address & 0xFC, 0) : 0xFFFFFFFF
  end

  def config_write(value)
    words = @functions[(@address >> 8) & 0xFFFF]
    words[@address & 0xFC] = value if words
  end

  def dma(length)
    address = @next_dma
    @next_dma += (length + 4095) & ~4095
    address
  end

  def card_at(address) = @cards.find { |card| card.covers?(address) }

  def peek(address, bytes)
    card = card_at(address)
    return card.read(address - card.base, bytes) if card

    (0...bytes).sum { |index| @memory[address + index] << (8 * index) }
  end

  def poke(address, value, bytes)
    card = card_at(address)
    return card.write(address - card.base, value, bytes) if card

    bytes.times { |index| @memory[address + index] = (value >> (8 * index)) & 0xFF }
  end
end

# HW, played by the PretendPC in PC
module HW
  class << self
    attr_accessor :pc

    def hw_ticks = pc.ticks
    def hw_outl(port, value) = port == 0xCF8 ? pc.config_address(value) : pc.config_write(value)
    def hw_inl(port) = port == 0xCFC ? pc.config_read : 0xFFFFFFFF
    def hw_inb(_port) = 0xFF
    def hw_outb(_port, _value) = nil
    def hw_inw(_port) = 0xFFFF
    def hw_outw(_port, _value) = nil
    def hw_map(address, _length) = address
    def hw_dma(length) = pc.dma(length)
    def hw_peek8(address) = pc.peek(address, 1)
    def hw_peek16(address) = pc.peek(address, 2)
    def hw_peek32(address) = pc.peek(address, 4)
    def hw_peek64(address) = pc.peek(address, 8)
    def hw_poke8(address, value) = pc.poke(address, value, 1)
    def hw_poke16(address, value) = pc.poke(address, value, 2)
    def hw_poke32(address, value) = pc.poke(address, value, 4)
    def hw_poke64(address, value) = pc.poke(address, value, 8)
  end
end

# An RTL8168's registers and what it does with its rings
class PretendRealtek
  MAC = [0x00, 0xE0, 0x4C, 0x68, 0x01, 0x02].freeze
  OWN = 1 << 31
  END_OF_RING = 1 << 30
  WHOLE = (1 << 29) | (1 << 28)

  attr_reader :base, :sent, :registers

  def initialize(base, answering: true)
    @base = base
    @answering = answering
    @registers = Array.new(256, 0)
    MAC.each_with_index { |byte, index| @registers[index] = byte }
    @sent = []
    @transmit_at = 0
    @receive_at = 0
  end

  def covers?(address) = address >= @base && address < @base + 256

  def read(offset, bytes)
    return (1 << (8 * bytes)) - 1 unless @answering

    (0...bytes).sum { |index| @registers[offset + index] << (8 * index) }
  end

  def write(offset, value, bytes)
    bytes.times { |index| @registers[offset + index] = (value >> (8 * index)) & 0xFF }
    @registers[0x37] &= ~0x10 # the reset is over at once
    send_frames if offset == 0x38 && value.anybits?(0x40)
  end

  def word(offset) = read(offset, 4)
  def ring(offset) = word(offset) | (word(offset + 4) << 32)
  def receiving? = @registers[0x37].anybits?(0x08)

  # the cable: a frame arrives into the next receive descriptor, if the
  # driver has given it to the card
  def delivered?(frame)
    descriptor = ring(0xE4) + (@receive_at * 16)
    flags = HW.hw_peek32(descriptor)
    return false if flags.nobits?(OWN) || !receiving?

    buffer = HW.hw_peek64(descriptor + 8)
    frame.each_with_index { |byte, index| HW.hw_poke8(buffer + index, byte) }
    HW.hw_poke32(descriptor, WHOLE | (frame.size + 4)) # with the checksum
    @receive_at = flags.anybits?(END_OF_RING) ? 0 : @receive_at + 1
    true
  end

  private

  def send_frames
    loop do
      descriptor = ring(0x20) + (@transmit_at * 16)
      flags = HW.hw_peek32(descriptor)
      break if flags.nobits?(OWN)

      buffer = HW.hw_peek64(descriptor + 8)
      @sent << Array.new(flags & 0x3FFF) { |index| HW.hw_peek8(buffer + index) }
      HW.hw_poke32(descriptor, flags & ~OWN)
      @transmit_at = flags.anybits?(END_OF_RING) ? 0 : @transmit_at + 1
    end
  end
end

# An Intel card's registers as plain memory that remembers every write: enough
# to see what the driver does to a card no emulator has
class PretendIntel
  attr_reader :base, :writes

  def initialize(base, mac_low, mac_high)
    @base = base
    @registers = Hash.new(0)
    @registers[0x0008] = 0x80080783 # STATUS: link up, 1000 Mb/s, full duplex
    @registers[0x5400] = mac_low
    @registers[0x5404] = mac_high
    @writes = []
  end

  def covers?(address) = address >= @base && address < @base + 0x20000
  def read(offset, _bytes) = @registers[offset]

  def write(offset, value, _bytes)
    @writes << [offset, value]
    @registers[offset] = value
  end
end

class NetworkCardsTest < Minitest::Test
  BRIDGE = (0x1C << 3) # 00:1c.0, a PCI Express port
  CARD = (2 << 8) # 02:00.0, behind it
  REGISTERS = 0xF000_0000

  def setup
    @pc = PretendPC.new
    HW.pc = @pc
    PCI.instance_variable_set(:@scanned, false) # PCI.devices looks once; each test is a new PC
    PCI.instance_variable_set(:@devices, [])
    @pc.add_function(0, { 0x00 => 0x29C08086, 0x08 => 0x06000000 }) # a host bridge
    @pc.add_function(BRIDGE, { 0x00 => 0xA3388086, 0x08 => 0x06040000, 0x0C => 0x00810000, 0x18 => 0x00020200 })
  end

  def add_realtek(answering: true)
    # I/O ports first, then 64-bit memory, as on the RTL8168's own board
    @pc.add_function(CARD, { 0x00 => 0x816810EC, 0x08 => 0x02000015, 0x10 => 0xE001,
                             0x18 => REGISTERS | 4, 0x1C => 0 })
    card = PretendRealtek.new(REGISTERS, answering: answering)
    @pc.add_card(card)
    card
  end

  def test_devices_behind_bridges_are_found
    add_realtek
    assert_equal [0, BRIDGE, CARD], PCI.devices
    assert_equal CARD, PCI.find_any(0x10EC, [0x8168], 2)
    assert_equal(-1, PCI.find_any(0x10EC, [0x8168], 3)) # not a display
    assert_equal REGISTERS, PCI.memory_bar(CARD)
  end

  def test_a_bridge_that_points_back_is_listed_once
    @pc.add_function(CARD, { 0x00 => 0xA3398086, 0x08 => 0x06040000, 0x18 => 0x00020201 }) # to bus 2 again
    assert_equal [0, BRIDGE, CARD], PCI.devices
  end

  def test_the_realtek_card_is_set_up
    card = add_realtek
    driver = NetworkCard.find
    assert_instance_of Rtl8169, driver
    assert driver.present?
    assert_equal PretendRealtek::MAC, driver.mac
    assert_equal 0x07, @pc.functions[CARD][0x04] & 0x07 # memory, I/O, DMA
    assert_equal 0x0C, card.registers[0x37] # receiving and sending
    assert_equal 0, card.registers[0x50] # the settings locked again
  end

  def test_frames_go_out_and_wrap_around_the_ring
    card = add_realtek
    driver = NetworkCard.find
    frames = Array.new(20) { |index| Array.new(42 + index, index) }
    frames.each { |frame| driver.transmit(frame) }
    assert_equal 20, card.sent.size
    card.sent.each_with_index do |sent, index|
      assert_equal 60, sent.size if index < 18 # short frames are padded
      assert_equal frames[index], sent[0, frames[index].size]
    end
  end

  def test_frames_come_in_and_wrap_around_the_ring
    card = add_realtek
    driver = NetworkCard.find
    assert_equal [], driver.receive
    70.times do |index|
      frame = Array.new(60 + index) { |byte| (byte + index) & 0xFF }
      assert card.delivered?(frame), "frame #{index} found no descriptor"
      assert_equal frame, driver.receive
    end
    assert_equal [], driver.receive
  end

  def test_a_card_that_does_not_answer_is_left_alone
    add_realtek(answering: false)
    driver = NetworkCard.find
    refute driver.present?
    assert_equal [], driver.receive
    driver.transmit([1, 2, 3]) # does nothing, and returns
  end

  # The I219 shares itself with the management engine: RubyOS must not reset
  # it, and finds its address where the firmware left it.
  def test_the_chipset_intel_card_is_taken_over_without_a_reset
    @pc.add_function(0x1F << 3, { 0x00 => 0x7A068086, 0x08 => 0x06010000, 0x0C => 0x00800000 }) # the chipset
    @pc.add_function((0x1F << 3) | 6, { 0x00 => 0x15BC8086, 0x08 => 0x02000010, 0x10 => REGISTERS })
    card = PretendIntel.new(REGISTERS, 0x56341200, 0x80009A78)
    @pc.add_card(card)
    driver = NetworkCard.find
    assert_instance_of E1000, driver
    assert_equal 'Intel I217/I218/I219', driver.name
    assert_equal [0x00, 0x12, 0x34, 0x56, 0x78, 0x9A], driver.mac
    refute(card.writes.any? { |offset, value| offset.zero? && value.anybits?(1 << 26) }, 'the card was reset')
    assert(card.writes.any? { |offset, value| offset == 0x18 && value.anybits?(1 << 28) }, 'driver not announced')
    assert(card.writes.any? { |offset, _| offset == 0x2800 }, 'no receive ring')
  end

  def test_no_card_at_all
    driver = NetworkCard.find
    refute driver.present?
    assert_equal 'none', NetworkCard.new.name
  end
end
