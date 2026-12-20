require_relative 'disk'

# The first IDE hard disk (the master on the primary channel, QEMU's
# -drive if=ide), driven in PIO mode: every sector goes through the data port
# as 256 16-bit words, and the driver polls the status register instead of
# taking the disk's interrupt. LBA28 addressing, so up to 128 GB.
#
# Data travels in Arrays of bytes (Integers 0..255): a caller hands in the
# Array and the offset of the first byte.
#
# An error or a timeout makes the disk failed? for good: every later read and
# write does nothing. So a caller can run a sequence of them and ask once at
# the end, and nothing is written after a write that went wrong.
class AtaDisk < Disk
  SECTOR_BYTES = 512
  MAX_SECTORS_PER_COMMAND = 255

  # the primary channel: the command block, and the control register
  DATA = 0x1F0
  SECTOR_COUNT = 0x1F2
  LBA_LOW = 0x1F3
  LBA_MID = 0x1F4
  LBA_HIGH = 0x1F5
  DRIVE = 0x1F6 # which drive, and the top four bits of the sector number
  COMMAND = 0x1F7 # when written
  STATUS = 0x1F7 # when read
  CONTROL = 0x3F6 # when written; read, it is the status again

  MASTER_WITH_LBA = 0xE0
  NO_INTERRUPTS = 0x02

  IDENTIFY = 0xEC
  READ_SECTORS = 0x20
  WRITE_SECTORS = 0x30
  CACHE_FLUSH = 0xE7

  BUSY = 0x80
  DEVICE_FAULT = 0x20
  DATA_REQUEST = 0x08
  ERROR = 0x01
  NO_DRIVE = 0x00 # what QEMU answers for an empty channel
  FLOATING_BUS = 0xFF # what a machine without the controller answers

  # words of the IDENTIFY answer
  CAPABILITIES_WORD = 49
  LBA_SUPPORTED = 0x200
  SECTOR_COUNT_WORD = 60
  MODEL_WORDS = (27..46)

  TIMEOUT_TICKS = 300 # 3 s
  MAX_POLLS = 20_000_000 # a second bound, for a clock that stands still

  # sectors on the disk (0: no disk) and what it calls itself
  attr_reader :sectors, :model

  def initialize
    super
    @sectors = 0
    @model = ''
    @failed = false
    identify
  end

  def present? = @sectors > 0
  def failed? = @failed
  def name = 'IDE disk'

  # reads count sectors, starting at sector lba, into bytes[offset..]
  def read(lba, count, bytes, offset)
    return unless accepted?(READ_SECTORS, lba, count)

    count.times do |index|
      return give_up unless ready?(true)

      read_sector(bytes, offset + (index * SECTOR_BYTES))
    end
  end

  # writes count sectors, starting at sector lba, from bytes[offset..]
  def write(lba, count, bytes, offset)
    return unless accepted?(WRITE_SECTORS, lba, count)

    count.times do |index|
      return give_up unless ready?(true)

      write_sector(bytes, offset + (index * SECTOR_BYTES))
    end
    give_up unless ready?(false)
  end

  # asks the disk to put what it holds in its write cache onto the medium
  def flush
    return unless usable?
    return give_up unless ready?(false)

    HW.hw_outb(DRIVE, MASTER_WITH_LBA)
    HW.hw_outb(COMMAND, CACHE_FLUSH)
    settle
    give_up unless ready?(false)
  end

  private

  def usable? = present? && !@failed

  def give_up
    @failed = true
  end

  # asks the drive who it is; leaves @sectors at 0 when nothing usable answers
  def identify
    HW.hw_outb(CONTROL, NO_INTERRUPTS)
    HW.hw_outb(DRIVE, MASTER_WITH_LBA)
    settle
    return if absent?(HW.hw_inb(STATUS))

    [SECTOR_COUNT, LBA_LOW, LBA_MID, LBA_HIGH].each { |port| HW.hw_outb(port, 0) }
    HW.hw_outb(COMMAND, IDENTIFY)
    settle
    return if absent?(HW.hw_inb(STATUS)) || !ata_answered?

    identity = Array.new(SECTOR_BYTES, 0)
    read_sector(identity, 0)
    return if word(identity, CAPABILITIES_WORD) & LBA_SUPPORTED == 0

    @sectors = word(identity, SECTOR_COUNT_WORD) | (word(identity, SECTOR_COUNT_WORD + 1) << 16)
    @model = model_name(identity)
  end

  def absent?(status) = [NO_DRIVE, FLOATING_BUS].include?(status)

  # A CD-ROM or a SATA drive answers IDENTIFY with a signature in the LBA
  # registers instead of data: this driver leaves those alone.
  def ata_answered?
    return false unless ready?(false)
    return false if HW.hw_inb(LBA_MID) != 0 || HW.hw_inb(LBA_HIGH) != 0

    ready?(true)
  end

  def word(bytes, index) = bytes[index * 2] | (bytes[(index * 2) + 1] << 8)

  # the model is ASCII with the two characters of every word swapped
  def model_name(identity)
    name = +''
    MODEL_WORDS.each do |index|
      name << identity[(index * 2) + 1].chr << identity[index * 2].chr
    end
    name.strip
  end

  # Selects the sectors and sends the command. Sectors that are not on the
  # disk are the caller's mistake, and stop the disk like an error does.
  def accepted?(command, lba, count)
    return false unless usable?

    in_range = count.between?(1, MAX_SECTORS_PER_COMMAND) && lba >= 0 && lba + count <= @sectors
    unless in_range && ready?(false)
      give_up
      return false
    end

    HW.hw_outb(DRIVE, MASTER_WITH_LBA | ((lba >> 24) & 0x0F))
    HW.hw_outb(SECTOR_COUNT, count)
    HW.hw_outb(LBA_LOW, lba & 0xFF)
    HW.hw_outb(LBA_MID, (lba >> 8) & 0xFF)
    HW.hw_outb(LBA_HIGH, (lba >> 16) & 0xFF)
    HW.hw_outb(COMMAND, command)
    settle
    true
  end

  # Waits until the drive is no longer busy, and with for_data until it
  # offers or wants a sector. False on an error, a fault or a timeout.
  def ready?(for_data)
    deadline = HW.hw_ticks + TIMEOUT_TICKS
    polls = 0
    while polls < MAX_POLLS
      status = HW.hw_inb(STATUS)
      if status & BUSY == 0
        return false if status & (ERROR | DEVICE_FAULT) != 0
        return true if !for_data || status & DATA_REQUEST != 0
      end
      return false if HW.hw_ticks > deadline

      polls += 1
    end
    false
  end

  # a drive needs 400 ns before its status is valid: four reads of the port take that long
  def settle
    4.times { HW.hw_inb(CONTROL) }
  end

  def read_sector(bytes, offset)
    last = offset + SECTOR_BYTES
    while offset < last
      word = HW.hw_inw(DATA)
      bytes[offset] = word & 0xFF
      bytes[offset + 1] = word >> 8
      offset += 2
    end
  end

  def write_sector(bytes, offset)
    last = offset + SECTOR_BYTES
    while offset < last
      HW.hw_outw(DATA, bytes[offset] | (bytes[offset + 1] << 8))
      offset += 2
    end
  end
end
