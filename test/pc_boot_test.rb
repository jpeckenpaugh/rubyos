# Tests of what lets RubyOS start on a PC, on the host's Ruby, against a
# machine made of Hashes: the firmware's framebuffer (lib/screen.rb and the
# pitch in Raster#present), the PCI scan over all buses with 64-bit memory
# regions (lib/hw.rb), and the PS/2 setup on a PC without the controller or
# with one that never answers (lib/input.rb).
#   ruby test/pc_boot_test.rb
require 'minitest/autorun'

# the C functions are this test's fake machine, below
class Module
  def ffi_func(*) = nil
end

require_relative '../lib/hw'
require_relative '../lib/gfx'
require_relative '../lib/host_link'
require_relative '../lib/input'
require_relative '../lib/screen'

# A machine for the drivers: video memory as 32-bit words, PCI configuration
# space, the PS/2 controller's status, the boot loader's framebuffer facts.
module HW
  class << self
    attr_accessor :words, :pci, :boot_info, :ps2_status, :ticking, :port_reads

    def reset
      @words = {}
      @pci = {}
      @boot_info = [0] * 11
      @ps2_status = 0xFF
      @ticking = true
      @ticks = 0
      @port_reads = 0
      @pci_address = 0
    end

    def hw_poke32(address, value) = @words[address] = value & 0xFFFFFFFF

    def hw_poke64(address, value)
      hw_poke32(address, value)
      hw_poke32(address + 4, value >> 32)
    end

    def hw_peek32(address) = @words.fetch(address, 0)
    def hw_poke8(*) = nil
    def hw_boot_info(field) = @boot_info[field]
    def hw_map_screen(address, _bytes) = address
    def hw_dma(_bytes) = 0x7000000
    def hw_ticks = @ticking ? (@ticks += 1) : 0

    def hw_inb(port)
      @port_reads += 1
      return 0x20 if port == 0x3FD # the serial port is ready
      return @ps2_status if port == Mouse::STATUS

      0xFF
    end

    def hw_outb(*) = nil
    def hw_outw(*) = nil
    def hw_inw(_port) = 0xFFFF

    def hw_outl(port, value)
      @pci_address = value if port == 0xCF8
    end

    def hw_inl(_port)
      device = (@pci_address >> 8) & 0xFFFF
      @pci.fetch([device, @pci_address & 0xFC], 0xFFFFFFFF)
    end
  end
end

class FirmwareScreenTest < Minitest::Test
  BASE = 0x80000000

  def setup
    HW.reset
    PCI.instance_variable_set(:@scanned, false)
    PCI.instance_variable_set(:@devices, [])
  end

  # a framebuffer of width x height whose rows are pitch bytes apart
  def firmware_mode(width, height, pitch)
    HW.boot_info = [BASE, pitch, width, height, 32, 16, 8, 8, 8, 0, 8]
  end

  def test_a_larger_mode_shows_the_desktop_in_its_middle
    firmware_mode(1920, 1080, 7936) # rows padded beyond 1920 * 4
    Screen.open(1280, 720)
    assert_equal [1280, 720], [Screen.width, Screen.height]
    assert_equal BASE + (180 * 7936) + (320 * 4), Screen.origin
    assert_match(/firmware framebuffer, 1920x1080, pitch 7936/, Screen.kind)
    assert_equal 7936, Display.pitch
  end

  def test_a_smaller_mode_shrinks_the_desktop
    firmware_mode(1024, 768, 4096)
    Screen.open(1280, 720)
    assert_equal [1024, 720], [Screen.width, Screen.height]
    assert_equal BASE + (24 * 4096), Screen.origin
  end

  def test_the_screen_is_black_around_the_desktop
    firmware_mode(16, 4, 128)
    HW.words[BASE + 124] = 0xFFFFFF
    Screen.open(8, 2)
    assert_equal 0, HW.words[BASE + 124]
    assert_equal 0, HW.words[BASE + (3 * 128) + 60]
  end

  def test_present_follows_the_pitch
    firmware_mode(16, 4, 128)
    Screen.open(8, 2)
    back = Canvas.new(8, 2)
    back.fill(0, 1, 8, 1, 0xFF123456)
    Display.present(back, Screen.origin, 0, 0, 8, 2)
    row_two = Screen.origin + 128
    assert_equal 0x123456, HW.words[row_two]
    assert_equal 0x123456, HW.words[row_two + 28]
    assert_equal 0, HW.words[row_two + 32] # the black beside the desktop
  end

  def test_red_in_the_lowest_byte
    HW.boot_info = [BASE, 64, 16, 2, 32, 0, 8, 8, 8, 16, 8]
    Screen.open(16, 2)
    back = Canvas.new(16, 2, 0xFF112233)
    Display.present(back, Screen.origin, 0, 0, 16, 2)
    assert_equal 0x332211, HW.words[BASE + 64 + 12]
  end

  def test_without_a_usable_framebuffer_the_display_card
    HW.boot_info = [BASE, 3840, 1280, 720, 24, 16, 8, 8, 8, 0, 8] # 24 bits a pixel: not used
    HW.pci[[16, 0]] = 0x11111234
    HW.pci[[16, 8]] = 0x03000000
    HW.pci[[16, 0x10]] = 0xFD000008
    Screen.open(1280, 720)
    assert_equal 0xFD000000, Screen.origin
    assert_equal 1280 * 4, Display.pitch
  end

  def test_an_unknown_card_without_a_framebuffer_is_not_drawn_on
    HW.pci[[16, 0]] = 0x10501AF4 # virtio-gpu: no Bochs interface, its regions hold registers
    HW.pci[[16, 8]] = 0x03000000
    HW.pci[[16, 0x10]] = 0xFE000008
    Screen.open(1280, 720)
    assert_equal HW.hw_dma(0), Screen.origin
    assert_match(/drawing into memory/, Screen.kind)
  end

  def test_no_screen_at_all_draws_into_memory
    Screen.open(1280, 720)
    assert_equal HW.hw_dma(0), Screen.origin
  end
end

class PciTest < Minitest::Test
  def setup
    HW.reset
    PCI.instance_variable_set(:@scanned, false)
    PCI.instance_variable_set(:@devices, [])
  end

  def device(bus, slot, function) = (bus << 8) | (slot << 3) | function

  def test_devices_behind_a_bridge_and_extra_functions
    HW.pci[[device(0, 1, 0), 0]] = 0x70008086
    HW.pci[[device(0, 1, 0), 0x0C]] = 0x00800000 # multi-function
    HW.pci[[device(0, 1, 1), 0]] = 0x70108086
    HW.pci[[device(3, 0, 0), 0]] = 0x15338086 # a network card on bus 3
    HW.pci[[device(3, 0, 0), 8]] = 0x02000000
    assert_equal [device(0, 1, 0), device(0, 1, 1), device(3, 0, 0)], PCI.devices
    assert_equal device(3, 0, 0), PCI.find(0x8086, 0x1533)
    assert_equal device(3, 0, 0), PCI.find_class(2)
    assert_equal '03:00.0  8086:1533  ?', PCI.scan.last
  end

  def test_functions_of_a_single_function_device_are_not_asked
    HW.pci[[device(0, 2, 0), 0]] = 0x11111234
    HW.pci[[device(0, 2, 0), 0x0C]] = 0 # header type 0, one function
    HW.pci[[device(0, 2, 5), 0]] = 0x11111234 # what such a device may answer
    assert_equal [device(0, 2, 0)], PCI.devices
  end

  def test_a_64_bit_memory_region
    nvme = device(1, 0, 0)
    HW.pci[[nvme, 0x10]] = 0x00000004 # 64 bits, its low half 0
    HW.pci[[nvme, 0x14]] = 0x00000060
    assert_equal 0x6000000000, PCI.bar(nvme, 0)
    assert_equal 0x6000000000, PCI.memory_bar(nvme)
  end

  def test_an_unset_64_bit_region_takes_both_registers
    card = device(0, 3, 0)
    HW.pci[[card, 0x10]] = 0x00000004 # 64 bits, no address
    HW.pci[[card, 0x14]] = 0
    HW.pci[[card, 0x18]] = 0xFE000000
    assert_equal 0xFE000000, PCI.memory_bar(card)
  end
end

class Ps2Test < Minitest::Test
  def setup
    HW.reset
  end

  def test_no_controller_is_noticed_at_once
    HW.ps2_status = 0xFF
    Mouse.new(1280, 720).setup
    assert_operator HW.port_reads, :<, 100
  end

  def test_a_controller_that_never_answers_is_given_up
    HW.ps2_status = 0 # never an answer waiting
    Mouse.new(1280, 720).setup
    assert_operator HW.port_reads, :<, 1000
  end

  def test_the_waits_end_without_a_running_timer
    HW.ps2_status = 2 # always busy
    HW.ticking = false
    Mouse.new(1280, 720).setup
    assert_operator HW.port_reads, :<=, Mouse::WAIT_LOOKS + 100
  end
end
