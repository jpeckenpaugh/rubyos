# Tests of the CMOS clock's decoding (lib/rtc.rb), the search of the ACPI
# tables (lib/acpi.rb) and the kernel command line (lib/timer.rb), on the
# host's Ruby:
#   ruby test/timer_test.rb
# HW is a made-up PC here: a byte array for memory and a CMOS chip.
require 'minitest/autorun'

module HW
  @memory = Hash.new(0)
  @cmos = Hash.new(0)
  @index = 0
  @status_a_reads = []

  class << self
    attr_accessor :cmos, :status_a_reads
  end

  def self.reset
    @memory = Hash.new(0)
    @cmos = Hash.new(0)
    @status_a_reads = []
    @boot_info = 0
  end

  def self.boot_info=(address)
    @boot_info = address
  end

  def self.hw_outb(port, value)
    @index = value if port == 0x70
  end

  # register A gives the next of status_a_reads while there are any
  def self.hw_inb(port)
    return 0xFF if port != 0x71
    return @status_a_reads.shift if @index == 0x0A && !@status_a_reads.empty?

    @cmos[@index]
  end

  def self.hw_peek8(address) = @memory[address]
  def self.hw_peek16(address) = hw_peek8(address) | (hw_peek8(address + 1) << 8)
  def self.hw_peek32(address) = hw_peek16(address) | (hw_peek16(address + 2) << 16)
  def self.hw_map(address, _length) = address
  def self.hw_multiboot = @boot_info

  def self.poke(address, bytes)
    bytes.each_with_index { |byte, i| @memory[address + i] = byte }
  end

  def self.poke32(address, value) = poke(address, [value].pack('V').bytes)
  def self.poke64(address, value) = poke(address, [value].pack('Q<').bytes)
end

module Serial
  def self.log(_text) = nil
end

require_relative '../lib/rtc'
require_relative '../lib/acpi'
require_relative '../lib/timer'

class CmosRtcTest < Minitest::Test
  def setup = HW.reset

  def test_bcd_and_24_hours_as_qemu_gives_them
    HW.cmos.merge!(0x0B => 0x02, 0 => 0x59, 4 => 0x23)
    assert_equal 59, CmosRtc.read(0)
    assert_equal 23, CmosRtc.read(4)
  end

  def test_binary_numbers
    HW.cmos.merge!(0x0B => 0x06, 0 => 59, 4 => 23)
    assert_equal 59, CmosRtc.read(0)
    assert_equal 23, CmosRtc.read(4)
  end

  def test_twelve_hours_bcd
    HW.cmos[0x0B] = 0x00
    { 0x12 => 0, 0x01 => 1, 0x11 => 11, 0x92 => 12, 0x81 => 13, 0x91 => 23 }.each do |register, hour|
      HW.cmos[4] = register
      assert_equal hour, CmosRtc.read(4), format('hours register 0x%02x', register)
    end
  end

  def test_twelve_hours_binary
    HW.cmos[0x0B] = 0x04
    { 12 => 0, 0x80 | 12 => 12, 0x80 | 7 => 19, 7 => 7 }.each do |register, hour|
      HW.cmos[4] = register
      assert_equal hour, CmosRtc.read(4)
    end
  end

  def test_waits_while_the_chip_updates
    HW.cmos.merge!(0x0B => 0x02, 0 => 0x30)
    HW.status_a_reads = [0xA6, 0xA6, 0xA6, 0x26]
    assert_equal 30, CmosRtc.read(0)
    assert_empty HW.status_a_reads
  end

  def test_a_chip_stuck_updating_does_not_hang
    HW.cmos.merge!(0x0A => 0xA6, 0x0B => 0x02, 0 => 0x30)
    assert_equal 30, CmosRtc.read(0)
  end

  def test_a_missing_chip_reads_as_zero
    HW.cmos.merge!(0x0B => 0xFF, 0 => 0xFF)
    assert_equal 0, CmosRtc.read(0)
  end

  def test_running
    HW.cmos[0x0A] = 0x26
    assert CmosRtc.running?
    HW.cmos[0x0A] = 0x06
    refute CmosRtc.running?
  end
end

class AcpiTest < Minitest::Test
  RSDT = 0x7FE0000
  FADT = 0x7FE1000
  HPET_TABLE = 0x7FE2000

  def setup
    HW.reset
    Acpi.instance_variable_set(:@searched, false)
  end

  def rsdp(address, rsdt)
    bytes = 'RSD PTR '.bytes + [0] + 'BOCHS '.bytes + [0] + [rsdt].pack('V').bytes
    bytes[8] = (256 - (bytes.sum & 0xFF)) & 0xFF
    HW.poke(address, bytes)
  end

  def table(address, signature, length)
    HW.poke(address, signature.bytes)
    HW.poke32(address + 4, length)
  end

  def tables(fadt_flags: 0, pm_port: 0x608)
    table(RSDT, 'RSDT', 36 + 8)
    HW.poke32(RSDT + 36, FADT)
    HW.poke32(RSDT + 40, HPET_TABLE)
    table(FADT, 'FACP', 244)
    HW.poke(FADT + 8, [3])
    HW.poke32(FADT + 76, pm_port)
    HW.poke(FADT + 91, [4])
    HW.poke32(FADT + 112, fadt_flags)
    table(HPET_TABLE, 'HPET', 56)
    HW.poke64(HPET_TABLE + 44, 0xFED00000)
  end

  def test_finds_the_rsdp_in_the_bios_area_and_the_timers
    rsdp(0xF5A30, RSDT)
    tables(fadt_flags: 0x100)
    assert_equal 0xF5A30, Acpi.rsdp
    assert_equal 0x608, Acpi.pm_timer_port
    assert Acpi.pm_timer_32_bits?
    assert_equal 0xFED00000, Acpi.hpet_base
    refute Acpi.no_cmos_clock?
  end

  def test_a_bad_checksum_is_no_rsdp
    rsdp(0xF5A30, RSDT)
    HW.poke(0xF5A30 + 8, [HW.hw_peek8(0xF5A38) ^ 1])
    assert_equal 0, Acpi.rsdp
    assert_equal 0, Acpi.pm_timer_port
    assert_equal 0, Acpi.hpet_base
  end

  # UEFI: the RSDP is in the ACPI memory the multiboot memory map names
  def test_finds_the_rsdp_through_the_memory_map
    info = 0x9000
    map = 0x9100
    HW.poke32(info, 0x40)
    HW.poke32(info + 44, 48)
    HW.poke32(info + 48, map)
    [[0, 0x9F000, 1], [RSDT - 0x10000, 0x20000, 3]].each_with_index do |(base, length, kind), i|
      entry = map + (i * 24)
      HW.poke32(entry, 20)
      HW.poke64(entry + 4, base)
      HW.poke64(entry + 12, length)
      HW.poke32(entry + 20, kind)
    end
    HW.boot_info = info
    rsdp(RSDT - 0x100, RSDT)
    tables
    assert_equal RSDT - 0x100, Acpi.rsdp
    assert_equal 0x608, Acpi.pm_timer_port
    refute Acpi.pm_timer_32_bits?
  end

  def test_no_cmos_clock_flag
    rsdp(0xE0000, RSDT)
    tables
    HW.poke(FADT + 109, [0x20])
    assert Acpi.no_cmos_clock?
  end
end

class CommandLineTest < Minitest::Test
  def setup = HW.reset

  def command_line(text)
    HW.poke32(0x9000, 0x04)
    HW.poke32(0x9000 + 16, 0xA000)
    HW.poke(0xA000, text.bytes + [0])
    HW.boot_info = 0x9000
  end

  def test_no_boot_loader_is_auto
    assert_equal 'auto', SystemTimer.command_line_choice
  end

  def test_timer_choice
    command_line('/boot/rubyos.elf timer=rtc quiet')
    assert_equal 'rtc', SystemTimer.command_line_choice
  end

  def test_other_words_are_auto
    command_line('/boot/rubyos.elf quiet')
    assert_equal 'auto', SystemTimer.command_line_choice
  end
end
