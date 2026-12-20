# Tests of what the AHCI and NVMe drivers share (lib/disk.rb), on the host's
# Ruby: sectors of 512 bytes on a device with blocks of 512 or 4096 bytes, the
# look at a disk's contents, and which disk FoundDisks.find picks.
#   ruby test/disk_test.rb
require 'minitest/autorun'

# the memory a DMA disk's buffer is in, 32 bits at a time
module HW
  @memory = Hash.new(0)

  def self.memory = @memory
  def self.hw_peek32(address) = @memory[address]
  def self.hw_poke32(address, value) = @memory[address] = value & 0xFFFF_FFFF
  def self.hw_ticks = 0
end

module Serial
  @lines = []

  def self.lines = @lines
  def self.log(text) = @lines << text
end

require_relative '../lib/disk'
require_relative '../lib/rubyfs'

# A device behind DmaDisk: its blocks are a byte Array, and a transfer copies
# between them and the buffer in HW's memory, as the controller would.
class FakeDmaDisk < DmaDisk
  attr_reader :bytes, :device_writes
  attr_writer :blocks

  def initialize(block_bytes, megabytes, buffer)
    super()
    @block_bytes = block_bytes
    @blocks = megabytes * 1_048_576 / block_bytes
    @blocks_per_command = BUFFER_BYTES / block_bytes
    @buffer = buffer
    @bytes = Array.new(megabytes * 1_048_576, 0)
    @device_writes = 0
  end

  def name = "fake #{@block_bytes}"

  private

  def transferred?(block, count, writing)
    raise 'over a buffer' if count > @blocks_per_command

    start = block * @block_bytes
    (count * @block_bytes / 4).times do |word|
      address = @buffer + (word * 4)
      at = start + (word * 4)
      if writing
        value = HW.hw_peek32(address)
        4.times { |n| @bytes[at + n] = (value >> (8 * n)) & 0xFF }
      else
        HW.hw_poke32(address, @bytes[at] | (@bytes[at + 1] << 8) | (@bytes[at + 2] << 16) | (@bytes[at + 3] << 24))
      end
    end
    @device_writes += 1 if writing
    true
  end

  def cache_flushed? = true
end

class DiskTest < Minitest::Test
  def setup
    @next_buffer = 0x100_0000
  end

  def disk(block_bytes = 4096, megabytes = 1)
    @next_buffer += 0x10_0000
    FakeDmaDisk.new(block_bytes, megabytes, @next_buffer)
  end

  def pattern(sectors, seed) = Array.new(sectors * 512) { |index| ((index * 7) + seed) & 0xFF }

  def test_sectors_count_in_512_bytes_whatever_the_block
    assert_equal 2048, disk(4096).sectors
    assert_equal 2048, disk(512).sectors
  end

  def test_a_single_sector_in_a_4096_byte_block_keeps_its_neighbours
    device = disk(4096)
    device.bytes.fill(0xAA)
    device.write(3, 1, pattern(1, 5), 0)

    assert_equal pattern(1, 5), device.bytes[3 * 512, 512]
    assert_equal [0xAA] * (3 * 512), device.bytes[0, 3 * 512]
    assert_equal [0xAA] * (4 * 512), device.bytes[4 * 512, 4 * 512]
  end

  def test_reads_and_writes_across_blocks_and_buffers
    [512, 4096].each do |block_bytes|
      device = disk(block_bytes)
      data = pattern(203, block_bytes) # more than a buffer, starting inside a block
      device.write(5, 203, data, 0)
      back = Array.new((203 * 512) + 9, 0)
      device.read(5, 203, back, 9)

      assert_equal data, back[9..]
      assert_equal data, device.bytes[5 * 512, 203 * 512]
      refute device.failed?
    end
  end

  def test_sectors_off_the_disk_stop_it
    device = disk
    device.read(2047, 2, Array.new(1024, 0), 0)

    assert_predicate device, :failed?
    device.write(0, 1, pattern(1, 1), 0)

    assert_equal 0, device.device_writes
  end

  def test_contents
    device = disk(4096, 1)

    assert_equal Disk::BLANK, device.contents
    device.bytes[200 * 1024] = 1 # past the 128 KB that count

    assert_equal Disk::BLANK, device.contents
    device.bytes[100 * 1024] = 1

    assert_equal Disk::FOREIGN, device.contents
    RubyFS::MAGIC.bytes.each_with_index { |byte, index| device.bytes[index] = byte }

    assert_equal Disk::RUBYFS, device.contents
  end

  def test_a_disk_too_small_for_rubyfs_is_not_blank
    small = disk(4096, 1)
    small.blocks = RubyFS::MIN_BLOCKS - 1

    assert_equal Disk::FOREIGN, small.contents
  end

  def test_rubyfs_on_4096_byte_blocks_survives_a_reboot
    device = disk(4096, 1)
    volume = RubyFS.new(device)

    assert_equal RubyFS::READY, volume.mount
    assert_equal RubyFS::STARTED, volume.begin_save('notes', 'hello ' * 1000)
    volume.save_step while volume.saving?
    volume.flush

    again = RubyFS.new(device)

    assert_equal RubyFS::READY, again.mount
    slot = (0...RubyFS::MAX_FILES).find { |index| again.name_at(index) == 'notes' }

    assert_equal 'hello ' * 1000, again.read_file(slot)
  end
end

# Disk.find over disks made here instead of the hardware's
class FoundDisks < Disk
  class << self
    attr_accessor :all
  end
end

class DiskFindTest < Minitest::Test
  def with_disks(disks)
    FoundDisks.all = disks
    yield
  end

  def foreign
    device = FakeDmaDisk.new(512, 1, 0x200_0000)
    device.bytes[510] = 0x55 # a partition table's signature
    device.bytes[511] = 0xAA
    device
  end

  def test_prefers_rubyfs_then_blank_and_leaves_a_foreign_disk_alone
    other = foreign
    blank = FakeDmaDisk.new(4096, 1, 0x300_0000)
    volume = FakeDmaDisk.new(512, 1, 0x400_0000)
    RubyFS.new(volume).mount # formats it

    with_disks([other, blank, volume]) { assert_same volume, FoundDisks.find }
    with_disks([other, blank]) { assert_same blank, FoundDisks.find }
    with_disks([other]) do
      chosen = FoundDisks.find

      assert_same other, chosen
      assert_equal RubyFS::FOREIGN, RubyFS.new(chosen).mount
    end
    assert_equal 0, other.device_writes
  end

  def test_no_disk
    with_disks([]) { refute_predicate FoundDisks.find, :present? }
  end
end
