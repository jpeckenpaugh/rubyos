# RubyFS: the format RubyOS keeps its files in on a disk. docs/DISK.md
# describes it; in short, in blocks of 4096 bytes:
#
#   block 0      the superblock: magic, version, sizes, a checksum
#   blocks 1-2   the directory: 128 entries of 64 bytes
#   blocks 3..   the block table: for every block, the next block of its file
#   the rest     file contents, in chains of blocks
#
# A blank disk is formatted when it is mounted. A disk with anything else on
# it, or with a volume that does not check out, is never written to.
#
# A file is written to free blocks first and enters the directory with one
# sector write at the end, so a power cut leaves the old or the new version.
# The directory decides which blocks are in use: whatever a crash left behind
# in the table is cleared at the next mount.
class RubyFS
  MAGIC = 'RubyOSFS'.freeze
  VERSION = 1
  BLOCK_BYTES = 4096
  SECTORS_PER_BLOCK = BLOCK_BYTES / Disk::SECTOR_BYTES
  MIN_BLOCKS = 64 # 256 KB
  MAX_BLOCKS = 16_384 # 64 MB: a larger disk is used up to here

  DIRECTORY_START = 1
  DIRECTORY_BLOCKS = 2
  ENTRY_BYTES = 64
  NAME_BYTES = 48
  ENTRIES_PER_BLOCK = BLOCK_BYTES / ENTRY_BYTES
  ENTRIES_PER_SECTOR = Disk::SECTOR_BYTES / ENTRY_BYTES
  MAX_FILES = DIRECTORY_BLOCKS * ENTRIES_PER_BLOCK

  TABLE_START = DIRECTORY_START + DIRECTORY_BLOCKS
  TABLE_ENTRY_BYTES = 4
  TABLE_ENTRIES_PER_BLOCK = BLOCK_BYTES / TABLE_ENTRY_BYTES
  TABLE_ENTRIES_PER_SECTOR = Disk::SECTOR_BYTES / TABLE_ENTRY_BYTES
  FREE = 0
  END_OF_FILE = 0xFFFF_FFFF

  # offsets in the superblock, after the magic
  VERSION_AT = 8
  BLOCK_BYTES_AT = 12
  TOTAL_BLOCKS_AT = 16
  DIRECTORY_START_AT = 20
  DIRECTORY_BLOCKS_AT = 24
  TABLE_START_AT = 28
  TABLE_BLOCKS_AT = 32
  DATA_START_AT = 36
  SUPERBLOCK_CHECKSUM_AT = 40

  # offsets in a directory entry, after the name
  SIZE_AT = 48
  FIRST_BLOCK_AT = 52
  CHECKSUM_AT = 56

  # A disk counts as blank when its first 128 KB are zero: other file systems
  # keep their first structures in that range.
  BLANK_CHECK_BLOCKS = 32

  # 32-bit FNV-1a, over the superblock and over every file's contents
  CHECKSUM_SEED = 0x811C_9DC5
  CHECKSUM_PRIME = 0x0100_0193

  # the volume's state
  NO_DISK = 0
  READY = 1
  FOREIGN = 2 # something else is on the disk
  DAMAGED = 3 # a RubyFS volume that does not check out
  FAILED = 4 # the disk stopped answering

  # what begin_save answers
  STARTED = 0
  NO_SPACE = 1
  DIRECTORY_FULL = 2
  BAD_NAME = 3

  def self.checksum(text)
    sum = CHECKSUM_SEED
    index = 0
    size = text.bytesize
    while index < size
      sum = ((sum ^ text.getbyte(index)) * CHECKSUM_PRIME) & 0xFFFF_FFFF
      index += 1
    end
    sum
  end

  def self.blocks_for(bytes) = (bytes + BLOCK_BYTES - 1) / BLOCK_BYTES

  def initialize(disk)
    @disk = disk
    @state = NO_DISK
    @formatted_now = false
    @block = Array.new(BLOCK_BYTES, 0)
    @sector = Array.new(Disk::SECTOR_BYTES, 0)
    @saving = false
    @save_name = ''
    @save_text = ''
    @save_blocks = [0]
    @save_index = 0
    plan_layout(0)
    reset_contents
  end

  # A disk that stops answering does nothing from then on (Disk#failed?),
  # so the methods here run their reads and writes without asking each time.
  def state = @disk.failed? ? FAILED : @state
  def ready? = state == READY

  attr_reader :disk

  # true when this boot found a blank disk and formatted it
  def formatted_now? = @formatted_now

  def free_bytes = @free_blocks * BLOCK_BYTES
  def capacity_bytes = [@total_blocks - @data_start, 0].max * BLOCK_BYTES

  # ---- mounting and formatting ----

  # looks at the disk and answers the state; a blank disk is formatted
  def mount
    @state = mounted_state
    state
  end

  # Erases the disk and makes an empty volume, whatever was on it.
  def format
    return unless @disk.present?

    plan_layout(blocks_on_disk)
    return unless large_enough?

    @saving = false # a save under way belongs to the old volume
    @save_text = ''
    write_empty_volume
    @state = READY
  end

  # ---- the files ----

  # the name in a directory slot; '' for a free one
  def name_at(slot) = @names[slot]

  # the contents of the file in a slot
  def read_file(slot)
    size = @sizes[slot]
    text = "\0" * size
    block = @firsts[slot]
    offset = 0
    while offset < size
      read_block(block)
      copy_to_text(text, offset, [size - offset, BLOCK_BYTES].min)
      offset += BLOCK_BYTES
      block = @table[block]
    end
    text
  end

  # false when the file's contents are not what was written
  def intact?(slot, text) = RubyFS.checksum(text) == @checksums[slot]

  # Reserves the blocks for a file. On STARTED, call save_step while saving?
  # The file is in the directory after that, and not before.
  def begin_save(name, text)
    return BAD_NAME if name.empty? || name.bytesize > NAME_BYTES || name.include?("\0")

    slot = slot_of(name)
    return DIRECTORY_FULL if slot < 0 && slot_of('') < 0

    needed = RubyFS.blocks_for(text.bytesize)
    if needed > @free_blocks
      return NO_SPACE if slot < 0 || needed > @free_blocks + RubyFS.blocks_for(@sizes[slot])

      remove(name) # the old version has to make room: no longer safe against a power cut
    end
    @save_name = name
    @save_text = text
    @save_blocks = allocate(needed)
    @save_index = 0
    @saving = true
    STARTED
  end

  def saving? = @saving && ready?

  # writes the next block of the file being saved; after the last, its directory entry
  def save_step
    return unless saving?
    return enter_in_directory if @save_index == @save_blocks.size

    copy_from_text(@save_text, @save_index * BLOCK_BYTES)
    write_block(@save_blocks[@save_index])
    @save_index += 1
  end

  # takes the file out of the directory and frees its blocks
  def remove(name)
    slot = slot_of(name)
    return if slot < 0

    first = @firsts[slot]
    blocks = RubyFS.blocks_for(@sizes[slot])
    set_entry(slot, '', 0, 0, 0)
    write_directory_sector(slot)
    release(first, blocks)
    write_dirty_table
  end

  # has the disk put what it was given on the medium
  def flush = @disk.flush

  private

  # ---- layout ----

  def blocks_on_disk = @disk.sectors / SECTORS_PER_BLOCK

  # where the table and the data go on a volume of so many blocks
  def plan_layout(blocks)
    @total_blocks = [blocks, MAX_BLOCKS].min
    @table_blocks = RubyFS.blocks_for(@total_blocks * TABLE_ENTRY_BYTES)
    @data_start = TABLE_START + @table_blocks
  end

  def large_enough? = @total_blocks >= MIN_BLOCKS

  def reset_contents
    @names = Array.new(MAX_FILES, '')
    @sizes = Array.new(MAX_FILES, 0)
    @firsts = Array.new(MAX_FILES, 0)
    @checksums = Array.new(MAX_FILES, 0)
    @table = Array.new(@total_blocks, FREE)
    @table_dirty = Array.new(@table_blocks * SECTORS_PER_BLOCK, false)
    @claimed = Array.new(@total_blocks, false)
    @free_blocks = [@total_blocks - @data_start, 0].max
    @next_search = @data_start
  end

  # ---- mounting ----

  def mounted_state
    return NO_DISK unless @disk.present?

    read_block(0)
    return load_volume if magic?

    plan_layout(blocks_on_disk)
    return FOREIGN unless large_enough? && blank?

    write_empty_volume
    @formatted_now = true
    READY
  end

  def magic?
    MAGIC.bytesize.times { |index| return false if @block[index] != MAGIC.getbyte(index) }
    true
  end

  def blank?
    BLANK_CHECK_BLOCKS.times do |block|
      read_block(block)
      return false if @disk.failed? || @block.any? { |byte| byte != 0 }
    end
    true
  end

  # with the superblock in @block: checks it, then reads the directory and the table
  def load_volume
    return DAMAGED unless superblock_valid?

    reset_contents
    load_directory
    load_table
    return FAILED if @disk.failed?
    return DAMAGED unless names_unique? && chains_valid?

    free_unclaimed_blocks
    READY
  end

  # A superblock is only believed when it is exactly what format would write
  # for a volume of its size, and that size fits on this disk.
  def superblock_valid?
    return false if get32(@block, SUPERBLOCK_CHECKSUM_AT) != block_checksum(SUPERBLOCK_CHECKSUM_AT)

    total = get32(@block, TOTAL_BLOCKS_AT)
    return false if total > blocks_on_disk || total > MAX_BLOCKS

    plan_layout(total)
    large_enough? &&
      get32(@block, VERSION_AT) == VERSION && get32(@block, BLOCK_BYTES_AT) == BLOCK_BYTES &&
      get32(@block, DIRECTORY_START_AT) == DIRECTORY_START &&
      get32(@block, DIRECTORY_BLOCKS_AT) == DIRECTORY_BLOCKS &&
      get32(@block, TABLE_START_AT) == TABLE_START && get32(@block, TABLE_BLOCKS_AT) == @table_blocks &&
      get32(@block, DATA_START_AT) == @data_start
  end

  def load_directory
    DIRECTORY_BLOCKS.times do |block|
      read_block(DIRECTORY_START + block)
      ENTRIES_PER_BLOCK.times do |index|
        entry = index * ENTRY_BYTES
        set_entry((block * ENTRIES_PER_BLOCK) + index, name_in_block(entry), get32(@block, entry + SIZE_AT),
                  get32(@block, entry + FIRST_BLOCK_AT), get32(@block, entry + CHECKSUM_AT))
      end
    end
  end

  def name_in_block(offset)
    length = 0
    length += 1 while length < NAME_BYTES && @block[offset + length] != 0
    name = "\0" * length
    length.times { |index| name.setbyte(index, @block[offset + index]) }
    name
  end

  def load_table
    @table_blocks.times do |block|
      read_block(TABLE_START + block)
      first = block * TABLE_ENTRIES_PER_BLOCK
      count = [TABLE_ENTRIES_PER_BLOCK, @total_blocks - first].min
      count.times { |index| @table[first + index] = get32(@block, index * TABLE_ENTRY_BYTES) }
    end
  end

  def names_unique?
    used = @names.reject(&:empty?)
    used.uniq.size == used.size
  end

  # Follows every file's chain: each block must be a data block that no other
  # file has, and the chain must end where the size says.
  def chains_valid?
    MAX_FILES.times do |slot|
      next if @names[slot].empty?
      return false unless chain_valid?(slot)
    end
    true
  end

  def chain_valid?(slot)
    needed = RubyFS.blocks_for(@sizes[slot])
    block = @firsts[slot]
    return block == 0 if needed == 0

    needed.times do
      return false if block < @data_start || block >= @total_blocks || @claimed[block]

      @claimed[block] = true
      block = @table[block]
    end
    block == END_OF_FILE
  end

  # the blocks no file has are free, whatever the table says
  def free_unclaimed_blocks
    @free_blocks = 0
    block = @data_start
    while block < @total_blocks
      unless @claimed[block]
        mark_table(block, FREE) if @table[block] != FREE
        @free_blocks += 1
      end
      block += 1
    end
  end

  # ---- formatting ----

  # Zeros where the superblock, the directory and the table go, then writes
  # the superblock: a format that is cut short leaves a disk that is still
  # not a volume.
  def write_empty_volume
    reset_contents
    @block.fill(0)
    @data_start.times { |block| write_block(block) }
    MAGIC.bytesize.times { |index| @block[index] = MAGIC.getbyte(index) }
    put32(@block, VERSION_AT, VERSION)
    put32(@block, BLOCK_BYTES_AT, BLOCK_BYTES)
    put32(@block, TOTAL_BLOCKS_AT, @total_blocks)
    put32(@block, DIRECTORY_START_AT, DIRECTORY_START)
    put32(@block, DIRECTORY_BLOCKS_AT, DIRECTORY_BLOCKS)
    put32(@block, TABLE_START_AT, TABLE_START)
    put32(@block, TABLE_BLOCKS_AT, @table_blocks)
    put32(@block, DATA_START_AT, @data_start)
    put32(@block, SUPERBLOCK_CHECKSUM_AT, block_checksum(SUPERBLOCK_CHECKSUM_AT))
    write_block(0)
    @disk.flush
  end

  # ---- saving ----

  # Puts the saved file in the directory: its chain in the table first, then
  # its entry, and only then the blocks of the version it replaces go free.
  def enter_in_directory
    slot = slot_of(@save_name)
    slot = slot_of('') if slot < 0
    old_first = @firsts[slot]
    old_blocks = @names[slot].empty? ? 0 : RubyFS.blocks_for(@sizes[slot])
    write_dirty_table
    first = @save_blocks.empty? ? 0 : @save_blocks[0]
    set_entry(slot, @save_name, @save_text.bytesize, first, RubyFS.checksum(@save_text))
    write_directory_sector(slot)
    release(old_first, old_blocks)
    write_dirty_table
    @save_text = ''
    @saving = false
  end

  # takes free blocks and chains them in the table; the caller checked there are enough
  def allocate(count)
    blocks = []
    block = @next_search
    while blocks.size < count
      block = @data_start if block >= @total_blocks
      blocks << block if @table[block] == FREE
      block += 1
    end
    @next_search = block
    blocks.each_with_index do |taken, index|
      mark_table(taken, index + 1 < count ? blocks[index + 1] : END_OF_FILE)
    end
    @free_blocks -= count
    blocks
  end

  def release(first, count)
    block = first
    count.times do
      following = @table[block]
      mark_table(block, FREE)
      block = following
    end
    @free_blocks += count
  end

  # the directory slot with this name, or -1
  def slot_of(name)
    MAX_FILES.times { |slot| return slot if @names[slot] == name }
    -1
  end

  def set_entry(slot, name, size, first, checksum)
    @names[slot] = name
    @sizes[slot] = size
    @firsts[slot] = first
    @checksums[slot] = checksum
  end

  # ---- sectors of the directory and the table ----

  # an entry changes on the disk by one write of its sector
  def write_directory_sector(slot)
    first_slot = slot - (slot % ENTRIES_PER_SECTOR)
    @sector.fill(0)
    ENTRIES_PER_SECTOR.times do |index|
      entry = index * ENTRY_BYTES
      name = @names[first_slot + index]
      name.bytesize.times { |byte| @sector[entry + byte] = name.getbyte(byte) }
      put32(@sector, entry + SIZE_AT, @sizes[first_slot + index])
      put32(@sector, entry + FIRST_BLOCK_AT, @firsts[first_slot + index])
      put32(@sector, entry + CHECKSUM_AT, @checksums[first_slot + index])
    end
    @disk.write((DIRECTORY_START * SECTORS_PER_BLOCK) + (slot / ENTRIES_PER_SECTOR), 1, @sector, 0)
  end

  def mark_table(block, value)
    @table[block] = value
    @table_dirty[block / TABLE_ENTRIES_PER_SECTOR] = true
  end

  def write_dirty_table
    @table_dirty.each_with_index do |dirty, sector|
      next unless dirty

      write_table_sector(sector)
      @table_dirty[sector] = false
    end
  end

  def write_table_sector(sector)
    first = sector * TABLE_ENTRIES_PER_SECTOR
    TABLE_ENTRIES_PER_SECTOR.times do |index|
      block = first + index
      put32(@sector, index * TABLE_ENTRY_BYTES, block < @total_blocks ? @table[block] : FREE)
    end
    @disk.write((TABLE_START * SECTORS_PER_BLOCK) + sector, 1, @sector, 0)
  end

  # ---- blocks and bytes ----

  def read_block(block) = @disk.read(block * SECTORS_PER_BLOCK, SECTORS_PER_BLOCK, @block, 0)
  def write_block(block) = @disk.write(block * SECTORS_PER_BLOCK, SECTORS_PER_BLOCK, @block, 0)

  def copy_to_text(text, offset, count)
    index = 0
    while index < count
      text.setbyte(offset + index, @block[index])
      index += 1
    end
  end

  # fills @block with the text from offset on, and zeros after its end
  def copy_from_text(text, offset)
    count = [text.bytesize - offset, BLOCK_BYTES].min
    index = 0
    while index < count
      @block[index] = text.getbyte(offset + index)
      index += 1
    end
    while index < BLOCK_BYTES
      @block[index] = 0
      index += 1
    end
  end

  # 32-bit numbers are stored with the low byte first
  def get32(bytes, offset)
    bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16) | (bytes[offset + 3] << 24)
  end

  def put32(bytes, offset, value)
    bytes[offset] = value & 0xFF
    bytes[offset + 1] = (value >> 8) & 0xFF
    bytes[offset + 2] = (value >> 16) & 0xFF
    bytes[offset + 3] = (value >> 24) & 0xFF
  end

  # the checksum of the first count bytes of @block
  def block_checksum(count)
    sum = CHECKSUM_SEED
    count.times { |index| sum = ((sum ^ @block[index]) * CHECKSUM_PRIME) & 0xFFFF_FFFF }
    sum
  end
end
