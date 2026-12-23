# What RubyFS needs from a disk, and which disk RubyOS keeps its files on.
#
# A disk counts in sectors of 512 bytes, whatever its own blocks are, and
# moves data in Arrays of bytes (Integers 0..255): a caller hands in the
# Array and the offset of the first byte. An error or a timeout makes a disk
# failed? for good, so nothing more is written after a write that went wrong.
#
# Three drivers answer to this: AtaDisk (lib/ata.rb, the old IDE ports of a
# virtual machine), AhciDisk (lib/ahci.rb, SATA) and NvmeDisk (lib/nvme.rb).
class Disk
  SECTOR_BYTES = 512

  # what the start of a disk holds
  RUBYFS = 0
  BLANK = 1
  FOREIGN = 2 # another system's data: never written to
  UNREADABLE = 3

  # the disk that stands for none
  def present? = false
  def failed? = false
  def sectors = 0
  def model = ''
  def name = 'no disk'
  # the size of the device's own sectors
  def block_bytes = SECTOR_BYTES

  def read(_lba, _count, _bytes, _offset); end
  def write(_lba, _count, _bytes, _offset); end
  def flush; end

  # The disk to keep the files on: the first one that holds a RubyFS
  # volume, else the first blank one, else the first one there is (which
  # RubyFS will then refuse to touch). Looking only reads.
  def self.find
    disks = all
    kinds = []
    disks.each do |disk|
      kinds << disk.contents
      Serial.log "disk: #{disk.description(kinds.last)}"
    end
    [RUBYFS, BLANK, FOREIGN].each do |wanted|
      index = kinds.index(wanted)
      return chosen(disks[index]) if index
    end
    Serial.log 'disk: none'
    Disk.new
  end

  # every disk a driver here can use, IDE first, so that a virtual machine
  # keeps the disk it has always used
  def self.all
    found = []
    if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && !(defined?(LINUX_AARCH64) && LINUX_AARCH64)
      virtio = VirtioBlk.new
      found << virtio if virtio.present?
    end
    if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && defined?(LINUX_AARCH64) && LINUX_AARCH64
      linux = LinuxDisk.new
      found << linux if linux.present?
    end
    ide = AtaDisk.new
    found << ide if ide.present?
    PCI.all_of(AhciController::CLASS_CODE).each do |location|
      AhciController.new(location).disks.each { |disk| found << disk }
    end
    PCI.all_of(NvmeDisk::CLASS_CODE).each do |location|
      nvme = NvmeDisk.new(location)
      found << nvme if nvme.present?
    end
    found
  end

  def self.chosen(disk)
    Serial.log "disk: using #{disk.name}"
    disk
  end

  # "NVMe namespace 1: Samsung SSD 980 1TB, 953869 MB in 4096-byte blocks, foreign"
  def description(kind)
    "#{name}: #{model}, #{sectors / 2048} MB in #{block_bytes}-byte blocks, " \
      "#{%w[RubyFS blank foreign unreadable][kind]}"
  end

  # Whether the disk starts with a RubyFS volume, is blank (RubyFS's rule:
  # the first 128 KB are zero) or holds something else. Reads only.
  def contents
    block = Array.new(RubyFS::BLOCK_BYTES, 0)
    read(0, RubyFS::SECTORS_PER_BLOCK, block, 0)
    return UNREADABLE if failed?
    return RUBYFS if starts_with_magic?(block)
    return FOREIGN if sectors < RubyFS::MIN_BLOCKS * RubyFS::SECTORS_PER_BLOCK

    blank_from?(block) ? BLANK : FOREIGN
  end

  private

  def starts_with_magic?(block)
    RubyFS::MAGIC.bytesize.times { |index| return false if block[index] != RubyFS::MAGIC.getbyte(index) }
    true
  end

  # with block 0 in block already
  def blank_from?(block)
    number = 0
    while number < RubyFS::BLANK_CHECK_BLOCKS
      read(number * RubyFS::SECTORS_PER_BLOCK, RubyFS::SECTORS_PER_BLOCK, block, 0) if number > 0
      return false if failed? || block.any? { |byte| byte != 0 }

      number += 1
    end
    true
  end
end

# A disk whose controller moves the data itself (DMA) through a buffer in
# memory: AHCI and NVMe. This part turns sectors of 512 bytes into the
# device's own blocks (512 or 4096 bytes) and back; a write that covers a
# block only in part reads the block first. The driver below supplies
# transferred? and cache_flushed?.
class DmaDisk < Disk
  BUFFER_BYTES = 32_768
  TIMEOUT_TICKS = 500 # 5 s for one command

  def initialize
    super
    @block_bytes = SECTOR_BYTES # the device's block
    @blocks = 0 # blocks on the device; 0: none usable
    @blocks_per_command = 1
    @buffer = 0 # BUFFER_BYTES of DMA memory
    @failed = false
    @model = ''
  end

  def present? = @blocks > 0
  def failed? = @failed
  def sectors = @blocks * (@block_bytes / SECTOR_BYTES)
  attr_reader :model, :block_bytes

  # reads count sectors, starting at sector lba, into bytes[offset..]
  def read(lba, count, bytes, offset)
    move(lba, count, bytes, offset, false) if accepted?(lba, count)
  end

  # writes count sectors, starting at sector lba, from bytes[offset..]
  def write(lba, count, bytes, offset)
    move(lba, count, bytes, offset, true) if accepted?(lba, count)
  end

  # asks the disk to put what it holds in its write cache onto the medium
  def flush
    give_up if usable? && !cache_flushed?
  end

  private

  def usable? = present? && !@failed

  def give_up
    @failed = true
  end

  # moves blocks between the device and the buffer; false on an error or a timeout
  def transferred?(_block, _count, _writing) = false
  def cache_flushed? = false

  # Sectors that are not on the disk are the caller's mistake, and stop
  # the disk like an error does.
  def accepted?(lba, count)
    return false unless usable?
    return true if count >= 1 && lba >= 0 && lba + count <= sectors

    give_up
    false
  end

  # in pieces of up to a buffer's worth of whole device blocks
  def move(lba, count, bytes, offset, writing)
    start = lba * SECTOR_BYTES
    finish = start + (count * SECTOR_BYTES)
    block = start / @block_bytes
    while block * @block_bytes < finish
      piece_start = block * @block_bytes
      blocks = [@blocks_per_command, (finish - piece_start + @block_bytes - 1) / @block_bytes].min
      piece_end = piece_start + (blocks * @block_bytes)
      from = [start, piece_start].max
      to = [finish, piece_end].min
      done = if writing
               piece_written?(block, blocks, bytes, offset + from - start, from - piece_start, to - from)
             else
               piece_read?(block, blocks, bytes, offset + from - start, from - piece_start, to - from)
             end
      return give_up unless done

      block += blocks
    end
  end

  def piece_read?(block, blocks, bytes, index, buffer_offset, length)
    return false unless transferred?(block, blocks, false)

    copy_from_buffer(bytes, index, buffer_offset, length)
    true
  end

  # a piece that covers its blocks only in part keeps the rest of them
  def piece_written?(block, blocks, bytes, index, buffer_offset, length)
    whole = buffer_offset == 0 && length == blocks * @block_bytes
    return false unless whole || transferred?(block, blocks, false)

    copy_to_buffer(bytes, index, buffer_offset, length)
    transferred?(block, blocks, true)
  end

  # four bytes at a time: lengths are whole sectors
  def copy_from_buffer(bytes, index, buffer_offset, length)
    address = @buffer + buffer_offset
    last = address + length
    while address < last
      word = HW.hw_peek32(address)
      bytes[index] = word & 0xFF
      bytes[index + 1] = (word >> 8) & 0xFF
      bytes[index + 2] = (word >> 16) & 0xFF
      bytes[index + 3] = (word >> 24) & 0xFF
      index += 4
      address += 4
    end
  end

  def copy_to_buffer(bytes, index, buffer_offset, length)
    address = @buffer + buffer_offset
    last = address + length
    while address < last
      word = bytes[index] | (bytes[index + 1] << 8) | (bytes[index + 2] << 16) | (bytes[index + 3] << 24)
      HW.hw_poke32(address, word)
      index += 4
      address += 4
    end
  end

  # the model or serial number in an IDENTIFY answer: ASCII, padded with spaces
  def text_at(address, length, swapped)
    text = +''
    length.times do |index|
      byte = HW.hw_peek8(address + (swapped ? index ^ 1 : index))
      text << (byte.between?(32, 126) ? byte.chr : ' ')
    end
    text.strip
  end
end

# Waiting on a device register in memory, never for ever
module Poll
  MAX_POLLS = 50_000_000 # a second bound, for a clock that stands still

  # Waits until the 32-bit register at address, masked, has the value. False
  # after ticks (100 a second), or when the device is gone (reads all ones).
  def self.reached?(address, mask, value, ticks)
    deadline = HW.hw_ticks + ticks
    polls = 0
    while polls < MAX_POLLS
      now = HW.hw_peek32(address)
      return false if now == 0xFFFF_FFFF
      return true if now & mask == value
      return false if HW.hw_ticks > deadline

      polls += 1
    end
    false
  end
end
