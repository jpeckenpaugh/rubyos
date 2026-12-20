# SATA disks through an AHCI controller (PCI class 01:06:01): what a PC's
# SATA ports are, QEMU's q35 machine and VirtualBox's "SATA" controller.
# Polled: no interrupt.
#
# The controller's registers are in memory (ABAR, base address register 5):
# a few global ones, then a block of 0x80 bytes for each of up to 32 ports.
# For a command the driver fills in a command header (in the port's command
# list) and a command table holding the ATA command as a FIS and the list of
# memory pieces (PRDT) to move, then sets the slot's bit in the port's
# command-issue register and polls until the controller clears it.
class AhciController
  CLASS_CODE = 0x010601 # mass storage, SATA, AHCI
  ABAR = 5
  REGISTER_BYTES = 0x1100

  # global registers
  CAPABILITIES = 0x00
  GLOBAL_CONTROL = 0x04
  PORTS_IMPLEMENTED = 0x0C
  CAPABILITIES_2 = 0x24
  HANDOFF = 0x28 # BIOS/OS handoff control and status

  AHCI_ENABLE = 1 << 31
  INTERRUPTS_ON = 1 << 1
  STAGGERED_SPIN_UP = 1 << 27 # in CAPABILITIES
  HANDOFF_SUPPORTED = 1 # in CAPABILITIES_2
  BIOS_OWNED = 1 << 0
  OS_OWNED = 1 << 1
  BIOS_BUSY = 1 << 4

  def initialize(location)
    @location = location
    @registers = 0
    @disks = []
    find_disks
  end

  # the SATA disks on the controller's ports that answered IDENTIFY
  attr_reader :disks

  private

  def read(register) = HW.hw_peek32(@registers + register)
  def write(register, value) = HW.hw_poke32(@registers + register, value)

  def find_disks
    address = PCI.memory_region(@location, ABAR)
    return if address == 0

    PCI.enable_polled(@location)
    @registers = HW.hw_map(address, REGISTER_BYTES)
    return if read(CAPABILITIES) == 0xFFFF_FFFF

    take_from_firmware
    write(GLOBAL_CONTROL, (read(GLOBAL_CONTROL) | AHCI_ENABLE) & ~INTERRUPTS_ON & 0xFFFF_FFFF)
    implemented = read(PORTS_IMPLEMENTED)
    spin_up = read(CAPABILITIES) & STAGGERED_SPIN_UP != 0
    32.times do |port|
      next if (implemented >> port) & 1 == 0

      disk = AhciDisk.new(@registers + 0x100 + (port * 0x80), port, spin_up)
      @disks << disk if disk.present?
    end
  end

  # The BIOS/OS handoff: where the firmware still drives the controller, it
  # is asked to let go, and given up to two seconds to finish what it does.
  def take_from_firmware
    return if read(CAPABILITIES_2) & HANDOFF_SUPPORTED == 0

    write(HANDOFF, read(HANDOFF) | OS_OWNED)
    return if Poll.reached?(@registers + HANDOFF, BIOS_OWNED, 0, 3) # 25 ms, in whole ticks

    Poll.reached?(@registers + HANDOFF, BIOS_OWNED, 0, 200) if read(HANDOFF) & BIOS_BUSY != 0
  end
end

# One SATA disk on one port of an AhciController
class AhciDisk < DmaDisk
  # a port's registers, from the start of its block
  COMMAND_LIST = 0x00 # and its upper half at 0x04
  RECEIVED_FIS = 0x08 # and its upper half at 0x0C
  INTERRUPT_STATUS = 0x10
  INTERRUPT_ENABLE = 0x14
  COMMAND = 0x18
  TASK_FILE = 0x20
  SIGNATURE = 0x24
  SATA_STATUS = 0x28
  SATA_ERROR = 0x30
  COMMAND_ISSUE = 0x38

  # in COMMAND
  START = 1 << 0
  SPIN_UP = 1 << 1
  POWER_ON = 1 << 2
  FIS_RECEIVE = 1 << 4
  FIS_RUNNING = 1 << 14
  LIST_RUNNING = 1 << 15

  DEVICE_PRESENT = 3 # SATA_STATUS's detection field: a device, and the link up
  SATA_DISK = 0x0000_0101 # the signature; a CD drive answers 0xEB14_0101
  TASK_FILE_ERROR = 1 << 30 # in INTERRUPT_STATUS
  BUSY = 0x80 # in TASK_FILE, the ATA status
  DATA_REQUEST = 0x08
  ERROR = 0x01

  # the port's memory, one page: command list, received FISes, one command table
  RECEIVED_FIS_AT = 1024
  COMMAND_TABLE_AT = 2048
  PRDT_AT = 0x80 # in the command table, after the command FIS
  REGISTER_FIS = 0x27 # host to device
  FIS_IS_COMMAND = 0x80
  LBA_MODE = 0x40
  FIS_DWORDS = 5
  HEADER_WRITE = 1 << 6

  # ATA commands
  IDENTIFY = 0xEC
  READ_DMA_EXT = 0x25
  WRITE_DMA_EXT = 0x35
  READ_DMA = 0xC8 # for a disk without 48-bit sector numbers
  WRITE_DMA = 0xCA
  FLUSH_CACHE_EXT = 0xEA
  FLUSH_CACHE = 0xE7

  # words of the IDENTIFY answer
  CAPABILITIES_WORD = 49
  LBA_SUPPORTED = 0x200
  SECTORS_28_WORD = 60
  FEATURES_WORD = 83
  LBA48_SUPPORTED = 1 << 10
  SECTORS_48_WORD = 100
  SECTOR_SIZE_WORD = 106
  LOGICAL_SECTOR_WORDS = 117
  MODEL_AT = 54
  MODEL_BYTES = 40

  STOP_TICKS = 60 # 600 ms; AHCI allows 500 for the engine to stop

  def initialize(port_registers, port, spin_up)
    super()
    @port_registers = port_registers
    @port = port
    @memory = 0
    @lba48 = true
    start_port(spin_up)
  end

  def name = "AHCI port #{@port}"

  private

  def read_port(register) = HW.hw_peek32(@port_registers + register)
  def write_port(register, value) = HW.hw_poke32(@port_registers + register, value)

  # Takes the port from the firmware and asks the disk who it is. Leaves
  # @blocks at 0 when there is no SATA disk, or it does not answer.
  # Every port is stopped first, an empty one too: UEFI firmware leaves FIS
  # receiving on, into its own memory, which RubyOS hands out as RAM. A disk
  # whose link came up later would write its first FIS into that memory.
  def start_port(spin_up)
    return unless stopped?

    spin_port_up if spin_up
    return unless read_port(SATA_STATUS) & 0x0F == DEVICE_PRESENT

    @memory = HW.hw_dma(4096)
    @buffer = HW.hw_dma(BUFFER_BYTES)
    return if @memory == 0 || @buffer == 0

    point_at_memory
    return unless started? && read_port(SIGNATURE) == SATA_DISK

    identify
  end

  # with staggered spin-up, a port's disk starts only when told to
  def spin_port_up
    command = read_port(COMMAND)
    return if command & SPIN_UP != 0

    write_port(COMMAND, command | SPIN_UP | POWER_ON)
    Poll.reached?(@port_registers + SATA_STATUS, 0x0F, DEVICE_PRESENT, 2)
  end

  # stops the port's command engine and FIS receiving, which the firmware may have left running
  def stopped?
    write_port(COMMAND, read_port(COMMAND) & ~START & 0xFFFF_FFFF)
    return false unless Poll.reached?(@port_registers + COMMAND, LIST_RUNNING, 0, STOP_TICKS)

    write_port(COMMAND, read_port(COMMAND) & ~FIS_RECEIVE & 0xFFFF_FFFF)
    Poll.reached?(@port_registers + COMMAND, FIS_RUNNING, 0, STOP_TICKS)
  end

  def point_at_memory
    write_port(COMMAND_LIST, @memory & 0xFFFF_FFFF)
    write_port(COMMAND_LIST + 4, @memory >> 32)
    write_port(RECEIVED_FIS, (@memory + RECEIVED_FIS_AT) & 0xFFFF_FFFF)
    write_port(RECEIVED_FIS + 4, (@memory + RECEIVED_FIS_AT) >> 32)
    write_port(INTERRUPT_ENABLE, 0)
    write_port(SATA_ERROR, 0xFFFF_FFFF) # these registers clear the bits written as 1
    write_port(INTERRUPT_STATUS, 0xFFFF_FFFF)
    write_port(COMMAND, read_port(COMMAND) | FIS_RECEIVE)
  end

  # once the disk is no longer busy, the command engine runs
  def started?
    return false unless Poll.reached?(@port_registers + TASK_FILE, BUSY | DATA_REQUEST, 0, TIMEOUT_TICKS)

    write_port(COMMAND, read_port(COMMAND) | START)
    true
  end

  def identify
    return unless command_succeeded?(IDENTIFY, 0, 0, 1, false)

    return if word(CAPABILITIES_WORD) & LBA_SUPPORTED == 0
    return unless sector_size == SECTOR_BYTES # a disk of 4096-byte sectors is left alone

    @lba48 = word(FEATURES_WORD) & LBA48_SUPPORTED != 0
    @model = text_at(@buffer + MODEL_AT, MODEL_BYTES, true)
    @blocks_per_command = BUFFER_BYTES / SECTOR_BYTES
    @blocks = @lba48 ? words(SECTORS_48_WORD, 4) : words(SECTORS_28_WORD, 2)
  end

  def word(index) = HW.hw_peek16(@buffer + (index * 2))

  # a number in count consecutive words, low word first
  def words(index, count)
    value = 0
    count.times { |n| value |= word(index + n) << (16 * n) }
    value
  end

  # bytes in a logical sector, when the disk says; else 512
  def sector_size
    info = word(SECTOR_SIZE_WORD)
    return SECTOR_BYTES unless info & 0xC000 == 0x4000 && info & (1 << 12) != 0

    words(LOGICAL_SECTOR_WORDS, 2) * 2
  end

  def transferred?(block, count, writing)
    if @lba48
      command_succeeded?(writing ? WRITE_DMA_EXT : READ_DMA_EXT, block, count, count, writing)
    else
      command_succeeded?(writing ? WRITE_DMA : READ_DMA, block, count, count, writing)
    end
  end

  def cache_flushed? = command_succeeded?(@lba48 ? FLUSH_CACHE_EXT : FLUSH_CACHE, 0, 0, 0, false)

  # Runs one ATA command in slot 0, moving sectors * 512 bytes through the
  # buffer. False on an error or a timeout.
  def command_succeeded?(ata_command, lba, count, sectors, writing)
    table = @memory + COMMAND_TABLE_AT
    fill_header(table, sectors, writing)
    fill_command_fis(table, ata_command, lba, count)
    write_port(INTERRUPT_STATUS, 0xFFFF_FFFF)
    write_port(COMMAND_ISSUE, 1)
    finished?
  end

  def fill_header(table, sectors, writing)
    regions = sectors > 0 ? 1 : 0
    HW.hw_poke32(@memory, FIS_DWORDS | (writing ? HEADER_WRITE : 0) | (regions << 16))
    HW.hw_poke32(@memory + 4, 0) # bytes moved, counted by the controller
    HW.hw_poke32(@memory + 8, table & 0xFFFF_FFFF)
    HW.hw_poke32(@memory + 12, table >> 32)
    return if regions == 0

    region = table + PRDT_AT
    HW.hw_poke32(region, @buffer & 0xFFFF_FFFF)
    HW.hw_poke32(region + 4, @buffer >> 32)
    HW.hw_poke32(region + 8, 0)
    HW.hw_poke32(region + 12, (sectors * SECTOR_BYTES) - 1)
  end

  # the command as a register FIS: command, sector number, sector count
  def fill_command_fis(table, ata_command, lba, count)
    16.times { |index| HW.hw_poke32(table + (index * 4), 0) }
    device = @lba48 ? LBA_MODE : LBA_MODE | ((lba >> 24) & 0x0F)
    HW.hw_poke32(table, REGISTER_FIS | (FIS_IS_COMMAND << 8) | (ata_command << 16))
    HW.hw_poke32(table + 4, (lba & 0xFF_FFFF) | (device << 24))
    HW.hw_poke32(table + 8, (lba >> 24) & 0xFF_FFFF)
    HW.hw_poke32(table + 12, count & 0xFFFF)
  end

  # polls until the controller has run the command
  def finished?
    deadline = HW.hw_ticks + TIMEOUT_TICKS
    polls = 0
    while polls < Poll::MAX_POLLS
      return false if read_port(INTERRUPT_STATUS) & TASK_FILE_ERROR != 0
      return read_port(TASK_FILE) & ERROR == 0 if read_port(COMMAND_ISSUE) & 1 == 0
      return false if HW.hw_ticks > deadline

      polls += 1
    end
    false
  end
end
