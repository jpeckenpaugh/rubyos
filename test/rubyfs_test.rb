# Tests of the disk format and of FileStore on it, on the host's Ruby:
#   ruby test/rubyfs_test.rb
# The disk is an Array of bytes with AtaDisk's interface; a "reboot" is a new
# RubyFS and FileStore on the same disk.
require 'minitest/autorun'

# the hardware an AtaDisk looks for: none
module HW
  def self.hw_inb(_port) = 0
  def self.hw_outb(_port, _value) = nil
  def self.hw_ticks = 0
end

module Serial
  def self.log(_text) = nil
end

module RubyOS
  Desktop = Struct.new(:toasts) do
    def notify(text) = toasts << text
  end

  def self.wm = (@wm ||= Desktop.new([]))
end

require_relative '../lib/ata'
require_relative '../lib/rubyfs'
# the live apps a new disk starts with (apps/live_examples.rb): none here
module LiveExamples
  FILES = [].freeze
end

require_relative '../lib/files'

class MemoryDisk
  attr_reader :bytes, :writes
  attr_writer :failed

  def initialize(megabytes)
    @bytes = Array.new(megabytes * 1_048_576, 0)
    @failed = false
    @writes = 0
  end

  def present? = true
  def failed? = @failed
  def sectors = @bytes.size / AtaDisk::SECTOR_BYTES
  def flush = nil

  def read(lba, count, into, offset)
    return if @failed

    into[offset, count * 512] = @bytes[lba * 512, count * 512]
  end

  def write(lba, count, from, offset)
    return if @failed

    @writes += 1
    @bytes[lba * 512, count * 512] = from[offset, count * 512]
  end
end

class RubyFSTest < Minitest::Test
  BLOCK = RubyFS::BLOCK_BYTES

  def setup
    @disk = MemoryDisk.new(1)
    RubyOS.wm.toasts.clear
  end

  # what a boot does: mount, load, and start the write-behind task
  def boot(disk = @disk)
    store = FileStore.new(RubyFS.new(disk))
    task = Fiber.new { store.write_behind }
    task.resume
    store.flush
    store
  end

  def toasts = RubyOS.wm.toasts

  def test_a_blank_disk_is_formatted_and_gets_the_default_files
    store = boot
    assert store.persistent?
    assert_equal %w[add.wasm checkers.wasm counter.wasm hello.elf hello.rb motd todo ttt.wasm],
                 store.names
    assert_includes toasts.join, 'New disk formatted'
    assert_equal 'RubyOSFS', @disk.bytes[0, 8].pack('C*')
  end

  def test_default_arm_hello_matches_committed_fixture
    fixture = File.binread(File.expand_path('fixtures/hello.elf', __dir__))
    assert_equal fixture.bytes, FileStore::HELLO_ELF.bytes
    assert_equal fixture.bytes, FileStore::DEFAULT_FILES['hello.elf'].bytes
  end

  def test_files_survive_a_reboot_and_defaults_are_not_recreated
    store = boot
    store['note'] = 'hello'
    store.delete('todo')
    store['motd'] = 'changed'
    store.flush
    again = boot
    assert_equal %w[add.wasm checkers.wasm counter.wasm hello.elf hello.rb motd note ttt.wasm],
                 again.names
    assert_equal 'hello', again['note']
    assert_equal 'changed', again['motd']
    assert_equal FileStore::HELLO, again['hello.rb']
  end

  def test_a_file_larger_than_a_block_with_any_bytes
    text = (0..255).map(&:chr).join.b * 80 # 20,480 bytes, zero bytes included
    text << 'tail'
    store = boot
    store['big.bin'] = text
    store['empty'] = ''
    store['utf8'] = 'Grüße — ♪'
    store.flush
    again = boot
    assert_equal text.bytes, again['big.bin'].bytes
    assert_equal '', again['empty']
    assert_equal 'Grüße — ♪'.bytes, again['utf8'].bytes
  end

  def test_writing_behind_takes_a_block_per_step
    store = boot
    store['big'] = 'x' * (5 * BLOCK)
    steps = 0
    while store.unsaved?
      store.sync_step
      steps += 1
    end
    assert_operator steps, :>=, 6
    assert_equal 'x' * (5 * BLOCK), boot['big']
  end

  def test_a_rewrite_frees_the_old_blocks
    store = boot
    free = store.disk_free_bytes
    3.times { |round| store['paint'] = round.to_s * (3 * BLOCK) and store.flush }
    assert_equal free - (3 * BLOCK), store.disk_free_bytes
    store.delete('paint')
    store.flush
    assert_equal free, store.disk_free_bytes
    assert_equal free, boot.disk_free_bytes
  end

  def test_a_full_disk_keeps_the_file_in_memory_and_says_so
    store = boot
    store['huge'] = 'x' * (store.disk_free_bytes + 1)
    store['fits'] = 'y' * store.disk_free_bytes
    store.flush
    assert_includes toasts.join, 'Disk full: huge is only in memory'
    assert_equal 0, store.disk_free_bytes
    assert_equal 'x', store['huge'][0]
    again = boot
    refute again.exist?('huge')
    assert_equal store['fits'], again['fits']
  end

  def test_a_file_left_out_is_announced_once_however_often_it_is_retried
    store = boot
    store['huge'] = 'x' * (store.disk_free_bytes + (3 * BLOCK))
    store.flush
    store.delete('motd')
    store.flush
    store.delete('todo')
    store.flush
    assert_equal 1, toasts.count('Disk full: huge is only in memory')
    store['huge'] = 'x' * (store.disk_free_bytes + BLOCK)
    store.flush
    assert_equal 2, toasts.count('Disk full: huge is only in memory')
  end

  def test_a_file_left_out_is_saved_once_there_is_room
    store = boot
    store['fill'] = 'y' * store.disk_free_bytes
    store.flush
    store['late'] = 'z' * BLOCK
    store.flush
    refute boot.exist?('late')
    store.delete('fill')
    store.flush
    assert_equal 'z' * BLOCK, boot['late']
  end

  def test_a_rename_on_a_full_disk
    store = boot
    store['old'] = 'y' * store.disk_free_bytes
    store.flush
    store['new'] = store['old'] # what the Files app does: write the new name, delete the old
    store.delete('old')
    store.flush
    again = boot
    assert_equal %w[add.wasm checkers.wasm counter.wasm hello.elf hello.rb motd new todo ttt.wasm],
                 again.names
    assert_equal store['new'], again['new']
  end

  def test_a_file_can_grow_into_its_own_blocks_on_a_full_disk
    store = boot
    store['a'] = 'y' * (store.disk_free_bytes - BLOCK)
    store.flush
    store['a'] = 'z' * (store.disk_free_bytes + store['a'].bytesize)
    store.flush
    assert_equal store['a'], boot['a']
  end

  def test_the_directory_holds_128_files
    store = boot
    130.times { |index| store["file#{index}"] = index.to_s }
    store.flush
    assert_includes toasts.join, 'The disk holds 128 files'
    assert_equal 128, boot.names.size
  end

  def test_a_name_too_long_for_the_directory_stays_in_memory
    store = boot
    store['n' * 48] = 'fits'
    store['n' * 49] = 'does not'
    store.flush
    assert_includes toasts.join, 'Name too long'
    again = boot
    assert again.exist?('n' * 48)
    refute again.exist?('n' * 49)
  end

  def test_a_foreign_disk_is_not_touched
    @disk.bytes[510] = 0x55 # a boot sector's signature
    @disk.bytes[511] = 0xAA
    store = boot
    refute store.persistent?
    assert_equal %w[add.wasm checkers.wasm counter.wasm hello.elf hello.rb motd todo ttt.wasm],
                 store.names
    store['note'] = 'in memory'
    store.flush
    assert_equal 0, @disk.writes
    assert_includes toasts.join, 'Unknown disk left untouched'
    assert_equal 'In memory, unknown disk', store.storage
  end

  def test_data_beyond_the_first_block_also_makes_a_disk_foreign
    @disk.bytes[65_536] = 1 # where btrfs has its superblock
    refute boot.persistent?
    assert_equal 0, @disk.writes
  end

  def test_garbage_in_the_superblock_is_not_touched
    boot['note'] = 'kept'
    boot
    @disk.bytes[16] ^= 0xFF # the block count, under the checksum
    writes = @disk.writes
    store = boot
    refute store.persistent?
    assert_includes toasts.join, 'Damaged disk left untouched'
    store['other'] = 'text'
    store.flush
    assert_equal writes, @disk.writes
  end

  def test_a_chain_that_leaves_the_disk_or_crosses_another_is_damage
    store = boot
    store['a'] = 'a' * (2 * BLOCK)
    store['b'] = 'b' * (2 * BLOCK)
    store.flush
    table = RubyFS::TABLE_START * BLOCK
    first_data_block = RubyFS::TABLE_START + 1
    entry = table + ((first_data_block + 3) * 4) # the first block of 'a', after the three default files
    crossed = @disk.bytes.dup
    @disk.bytes[entry, 4] = [0xEE, 0xEE, 0xEE, 0x00]
    refute boot.persistent?
    @disk.bytes.replace(crossed)
    @disk.bytes[entry, 4] = [first_data_block + 6, 0, 0, 0] # into 'b'
    refute boot.persistent?
    @disk.bytes.replace(crossed)
    assert boot.persistent?
  end

  def test_a_file_with_changed_contents_is_left_out
    store = boot
    store['note'] = 'sesame'
    store.flush
    at = @disk.bytes.each_cons(6).find_index { |bytes| bytes == 'sesame'.bytes }
    @disk.bytes[at] = 'j'.ord
    again = boot
    assert again.persistent?
    refute again.exist?('note')
    assert_includes toasts.join, '1 damaged file on the disk left out'
    again['note'] = 'new'
    again.flush
    assert_equal 'new', boot['note']
  end

  def test_blocks_a_crash_left_in_the_table_are_free_again
    store = boot
    free = store.disk_free_bytes
    volume = RubyFS.new(@disk)
    volume.mount
    volume.begin_save('lost', 'x' * (3 * BLOCK))
    3.times { volume.save_step } # the blocks, but not the table and the entry
    assert_equal free, boot.disk_free_bytes
    refute boot.exist?('lost')
  end

  def test_a_disk_that_fails_is_given_up
    store = boot
    store['note'] = 'x'
    @disk.failed = true
    store.flush
    refute store.persistent?
    assert_includes toasts.join, 'The disk failed'
    assert_equal 'x', store['note']
  end

  def test_format_disk_takes_over_a_foreign_disk
    @disk.bytes[511] = 0xAA
    store = boot
    store['note'] = 'mine'
    assert_match(/On disk/, store.format_disk)
    store.flush
    assert_equal %w[add.wasm checkers.wasm counter.wasm hello.elf hello.rb motd note todo ttt.wasm],
                 boot.names
  end

  def test_a_volume_smaller_than_the_disk_and_a_disk_too_small
    small = MemoryDisk.new(1)
    small.bytes.pop(1_048_576 - (63 * BLOCK))
    refute boot(small).persistent?
    assert boot.persistent?
    @disk.bytes.concat(Array.new(BLOCK, 0)) # a volume made on a smaller disk still mounts
    assert boot.persistent?
  end
end
