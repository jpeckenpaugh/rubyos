# Intel's gigabit network cards. They all descend from the 82540EM, "e1000"
# (VirtualBox's "Intel PRO/1000 MT Desktop" and QEMU's -device e1000), and
# still send with its oldest ("legacy") descriptors, so one driver serves them:
#
#   CLASSIC  82540EM, 82545EM, 82544GC: QEMU's e1000 cards, VirtualBox's
#   EXPRESS  82574L: QEMU's -device e1000e (Linux: e1000e)
#   CHIPSET  I217, I218, I219: the card built into Intel's chipsets, in most
#            Intel desktops and laptops since 2013 (Linux: e1000e, "PCH")
#   QUEUES   82576, I210, I211: QEMU's -device igb (Linux: igb); several
#            rings, so the rings' registers are elsewhere and must be
#            enabled, and receiving takes the newer descriptors
#
# CHIPSET, I210 and I211 are not emulated anywhere and untested (see
# docs/NETWORK.md). Polled: no interrupt.
#
# The card's registers are in memory. It receives into a ring of descriptors,
# each naming a buffer and saying when the card has filled it, and sends from
# a second ring the same way.
class E1000 < NetworkCard
  VENDOR = 0x8086
  NETWORK = 0x02 # the PCI class of network cards
  REGISTER_BYTES = 0x20000

  CLASSIC = 0
  EXPRESS = 1
  CHIPSET = 2
  QUEUES = 3
  NAMES = ['Intel e1000', 'Intel 82574L', 'Intel I217/I218/I219', 'Intel 82576/I210/I211'].freeze

  # device ids by family, from Linux's e1000, e1000e and igb drivers
  CLASSIC_IDS = [0x100E, 0x100F, 0x100C].freeze
  EXPRESS_IDS = [0x10D3].freeze
  CHIPSET_IDS = [0x153A, 0x153B, 0x155A, 0x1559, 0x15A0, 0x15A1, 0x15A2, 0x15A3, # I217, I218
                 0x156F, 0x1570, 0x15B7, 0x15B8, 0x15B9, 0x15D7, 0x15D8, 0x15E3, 0x15D6, # I219 from here
                 0x15BD, 0x15BE, 0x15BB, 0x15BC, 0x15DF, 0x15E0, 0x15E1, 0x15E2,
                 0x0D4E, 0x0D4F, 0x0D4C, 0x0D4D, 0x0D53, 0x0D55, 0x15FB, 0x15FC, 0x15F9, 0x15FA,
                 0x15F4, 0x15F5, 0x1A1E, 0x1A1F, 0x1A1C, 0x1A1D, 0x0DC5, 0x0DC6, 0x0DC7, 0x0DC8,
                 0x550A, 0x550B, 0x550C, 0x550D, 0x550E, 0x550F, 0x5510, 0x5511, 0x57A0, 0x57A1].freeze
  QUEUES_IDS = [0x10C9, 0x10E6, 0x10E7, 0x10E8, 0x1526, 0x150A, # 82576
                0x1533, 0x157B, 0x1539].freeze # I210 copper, I210 without flash, I211

  # registers, from the start of the card's memory
  CONTROL = 0x0000
  STATUS = 0x0008
  EEPROM_READ = 0x0014
  CONTROL_MORE = 0x0018
  PHY_ACCESS = 0x0020 # the card's line to its PHY, the chip at the cable end
  INTERRUPT_MASK_CLEAR = 0x00D8
  RECEIVE_CONTROL = 0x0100
  TRANSMIT_CONTROL = 0x0400
  TRANSMIT_GAP = 0x0410
  RECEIVE_RING = 0x2800 # then its upper half, length, head and tail
  TRANSMIT_RING = 0x3800
  QUEUE_RECEIVE_RING = 0xC000 # the first of QUEUES' rings
  QUEUE_TRANSMIT_RING = 0xE000
  RING_HIGH = 0x04
  RING_BYTES = 0x08
  RING_BUFFER_SIZE = 0x0C # of a QUEUES receive ring
  RING_HEAD = 0x10
  RING_TAIL = 0x18
  RING_CONTROL = 0x28 # of a QUEUES ring
  MULTICAST_TABLE = 0x5200 # 128 words
  ADDRESS_LOW = 0x5400
  ADDRESS_HIGH = 0x5404

  RESET = 1 << 26
  LINK_UP = 1 << 6
  DRIVER_LOADED = 1 << 28 # in CONTROL_MORE: tells the firmware a driver runs the card
  RING_ENABLE = 1 << 25 # in RING_CONTROL
  # in PHY_ACCESS: write a register of PHY number 1; READY when it is done
  PHY_WRITE = (1 << 21) | (1 << 26)
  PHY_READY = 1 << 28
  # the PHY's control register: negotiate speed with the other end, now
  NEGOTIATE = 0x1000 | 0x0200 | 0x0100 | 0x0040
  BUFFER_2K = 2 # in RING_BUFFER_SIZE, in KB
  NOT_ANSWERING = 0xFFFFFFFF # what a card that is gone or asleep reads
  # receiver on, broadcasts too, 2048-byte buffers, checksum stripped
  RECEIVE_SETTINGS = (1 << 1) | (1 << 15) | (1 << 26)
  # transmitter on, short frames padded, the usual collision settings
  TRANSMIT_SETTINGS = (1 << 1) | (1 << 3) | (0x10 << 4) | (0x40 << 12)
  USUAL_GAP = 0x0060200A

  DESCRIPTOR_BYTES = 16
  BUFFER_BYTES = 2048
  RECEIVE_DESCRIPTORS = 32
  TRANSMIT_DESCRIPTORS = 8
  # in a legacy descriptor: the buffer's address (8 bytes), then
  LENGTH_AT = 8
  COMMAND_AT = 11 # of a transmit descriptor
  STATUS_AT = 12
  ERRORS_AT = 13 # of a receive descriptor
  # QEMU's igb takes only "advanced" receive descriptors: the buffer's
  # address, then a second address the card answers over. The answer has the
  # status and errors in the third word and the length in the fourth, so the
  # driver writes both addresses again before the card may use it again.
  ADVANCED_STATUS_AT = 8
  ADVANCED_LENGTH_AT = 12
  ADVANCED_ERROR = 1 << 31 # in the third word: the frame arrived damaged
  ADVANCED = 1 << 25 # in RING_BUFFER_SIZE
  DONE = 0x01
  WHOLE_FRAME = 0x02
  SEND_WHOLE_FRAME = 0x01 | 0x02 | 0x08 # end of packet, add the checksum, report when done

  def initialize
    super
    @device = PCI.find_any(VENDOR, CLASSIC_IDS + EXPRESS_IDS + CHIPSET_IDS + QUEUES_IDS, NETWORK)
    @family = present? ? family_of(PCI.read(@device, 0) >> 16) : CLASSIC
    @registers = 0
    @receive_register = @family == QUEUES ? QUEUE_RECEIVE_RING : RECEIVE_RING
    @transmit_register = @family == QUEUES ? QUEUE_TRANSMIT_RING : TRANSMIT_RING
    @receive_ring = 0
    @receive_buffers = 0
    @receive_at = 0
    @transmit_ring = 0
    @transmit_buffers = 0
    @transmit_at = 0
    set_up_card if present?
  end

  def name = NAMES[@family]
  def present? = @device >= 0

  def receive
    return [] unless present?

    descriptor = @receive_ring + (@receive_at * DESCRIPTOR_BYTES)
    return [] if HW.hw_peek8(descriptor + (@family == QUEUES ? ADVANCED_STATUS_AT : STATUS_AT)) & DONE == 0

    frame = @family == QUEUES ? advanced_frame(descriptor) : received_frame(descriptor)
    give_back(descriptor)
    write(@receive_register + RING_TAIL, @receive_at) # the card may fill this one again
    @receive_at = (@receive_at + 1) % RECEIVE_DESCRIPTORS
    frame
  end

  def transmit(frame)
    return if !present? || frame.size > LONGEST_FRAME

    descriptor = @transmit_ring + (@transmit_at * DESCRIPTOR_BYTES)
    length = store_frame(@transmit_buffers + (@transmit_at * BUFFER_BYTES), frame)
    HW.hw_poke16(descriptor + LENGTH_AT, length)
    HW.hw_poke8(descriptor + COMMAND_AT, SEND_WHOLE_FRAME)
    HW.hw_poke8(descriptor + STATUS_AT, 0)
    @transmit_at = (@transmit_at + 1) % TRANSMIT_DESCRIPTORS
    write(@transmit_register + RING_TAIL, @transmit_at)
    wait_until_sent(descriptor)
  end

  private

  def read(register) = HW.hw_peek32(@registers + register)
  def write(register, value) = HW.hw_poke32(@registers + register, value)

  def family_of(id)
    return EXPRESS if EXPRESS_IDS.include?(id)
    return CHIPSET if CHIPSET_IDS.include?(id)
    return QUEUES if QUEUES_IDS.include?(id)

    CLASSIC
  end

  # a frame in several buffers, or one with an error, is dropped
  def received_frame(descriptor)
    status = HW.hw_peek8(descriptor + STATUS_AT)
    return [] if status & WHOLE_FRAME == 0 || HW.hw_peek8(descriptor + ERRORS_AT) != 0

    frame_at(@receive_buffers + (@receive_at * BUFFER_BYTES), HW.hw_peek16(descriptor + LENGTH_AT))
  end

  def advanced_frame(descriptor)
    status = HW.hw_peek32(descriptor + ADVANCED_STATUS_AT)
    return [] if status & WHOLE_FRAME == 0 || status & ADVANCED_ERROR != 0

    frame_at(@receive_buffers + (@receive_at * BUFFER_BYTES), HW.hw_peek16(descriptor + ADVANCED_LENGTH_AT))
  end

  # makes the descriptor ready to be filled again
  def give_back(descriptor)
    if @family == QUEUES
      HW.hw_poke64(descriptor, @receive_buffers + (@receive_at * BUFFER_BYTES))
      HW.hw_poke64(descriptor + 8, 0)
    else
      HW.hw_poke8(descriptor + STATUS_AT, 0)
    end
  end

  def wait_until_sent(descriptor)
    deadline = HW.hw_ticks + 10
    nil while HW.hw_peek8(descriptor + STATUS_AT) & DONE == 0 && HW.hw_ticks < deadline
  end

  # A card with no address for its registers, or one that does not answer
  # (switched off, or asleep), is left alone: the system boots without it.
  def set_up_card
    address = PCI.memory_region(@device, 0)
    @registers = address == 0 ? 0 : map_registers(address)
    if @registers == 0
      @device = -1
      return
    end

    reset
    @mac = read_address
    128.times { |index| write(MULTICAST_TABLE + (index * 4), 0) }
    set_up_receiving
    set_up_transmitting
  end

  # the registers' address, or 0 for a card that does not answer
  def map_registers(address)
    PCI.enable(@device)
    registers = HW.hw_map(address, REGISTER_BYTES)
    HW.hw_peek32(registers + STATUS) == NOT_ANSWERING ? 0 : registers
  end

  # Firmware may have left the card running (a network boot), so it stops
  # first. The chipset's card is shared with the management engine, and
  # Linux resets it only after a handshake with it; RubyOS takes that card
  # over as the firmware left it instead.
  def reset
    write(INTERRUPT_MASK_CLEAR, 0xFFFFFFFF) # polled
    write(RECEIVE_CONTROL, 0)
    write(TRANSMIT_CONTROL, 0)
    reset_card unless @family == CHIPSET
    write(INTERRUPT_MASK_CLEAR, 0xFFFFFFFF)
    write(CONTROL, read(CONTROL) | LINK_UP)
    write(CONTROL_MORE, read(CONTROL_MORE) | DRIVER_LOADED) unless @family == CLASSIC
    negotiate_link if @family == QUEUES
  end

  # The QUEUES cards bring the link up only once the PHY has negotiated with
  # the other end, and Linux starts that after a reset; so does RubyOS.
  def negotiate_link
    write(PHY_ACCESS, PHY_WRITE | NEGOTIATE) # register 0, the PHY's control
    deadline = HW.hw_ticks + 10
    nil while read(PHY_ACCESS) & PHY_READY == 0 && HW.hw_ticks < deadline
  end

  # The newer cards cannot be read for a moment after the reset (Linux waits
  # a few milliseconds), so they get two ticks before the first read.
  def reset_card
    write(CONTROL, read(CONTROL) | RESET)
    deadline = HW.hw_ticks + 20
    settled = HW.hw_ticks + (@family == CLASSIC ? 0 : 2)
    nil while HW.hw_ticks < settled
    nil while read(CONTROL) & RESET != 0 && HW.hw_ticks < deadline
  end

  # The address is in the card's registers after a reset; a card that leaves
  # them empty keeps it in the first three words of its EEPROM.
  def read_address
    low = read(ADDRESS_LOW)
    high = read(ADDRESS_HIGH) & 0xFFFF
    if low == 0 && high == 0
      words = Array.new(3) { |index| eeprom_word(index) }
      low = words[0] | (words[1] << 16)
      high = words[2]
      write(ADDRESS_LOW, low)
      write(ADDRESS_HIGH, high | 0x80000000) # the address is valid
    end
    [low & 0xFF, (low >> 8) & 0xFF, (low >> 16) & 0xFF, (low >> 24) & 0xFF, high & 0xFF, (high >> 8) & 0xFF]
  end

  # The 82540EM has the word's number at bit 8 and says it is done in bit 4;
  # the later cards moved them to bit 2 and bit 1.
  def eeprom_word(index)
    classic = @family == CLASSIC
    write(EEPROM_READ, (index << (classic ? 8 : 2)) | 1)
    done = classic ? 0x10 : 0x02
    deadline = HW.hw_ticks + 10
    nil while read(EEPROM_READ) & done == 0 && HW.hw_ticks < deadline
    (read(EEPROM_READ) >> 16) & 0xFFFF
  end

  # hw_dma memory is mapped one to one and zeroed, so its address is the one
  # the card needs
  def set_up_receiving
    @receive_ring = HW.hw_dma(RECEIVE_DESCRIPTORS * DESCRIPTOR_BYTES)
    @receive_buffers = HW.hw_dma(RECEIVE_DESCRIPTORS * BUFFER_BYTES)
    RECEIVE_DESCRIPTORS.times do |index|
      HW.hw_poke64(@receive_ring + (index * DESCRIPTOR_BYTES), @receive_buffers + (index * BUFFER_BYTES))
    end
    point_at_ring(@receive_register, @receive_ring, RECEIVE_DESCRIPTORS)
    write(@receive_register + RING_BUFFER_SIZE, ADVANCED | BUFFER_2K) if @family == QUEUES
    enable_ring(@receive_register)
    write(@receive_register + RING_TAIL, RECEIVE_DESCRIPTORS - 1)
    write(RECEIVE_CONTROL, RECEIVE_SETTINGS)
  end

  def set_up_transmitting
    @transmit_ring = HW.hw_dma(TRANSMIT_DESCRIPTORS * DESCRIPTOR_BYTES)
    @transmit_buffers = HW.hw_dma(TRANSMIT_DESCRIPTORS * BUFFER_BYTES)
    TRANSMIT_DESCRIPTORS.times do |index|
      HW.hw_poke64(@transmit_ring + (index * DESCRIPTOR_BYTES), @transmit_buffers + (index * BUFFER_BYTES))
    end
    point_at_ring(@transmit_register, @transmit_ring, TRANSMIT_DESCRIPTORS)
    enable_ring(@transmit_register)
    write(TRANSMIT_GAP, USUAL_GAP)
    write(TRANSMIT_CONTROL, TRANSMIT_SETTINGS)
  end

  def point_at_ring(register, address, descriptors)
    write(register, address & 0xFFFFFFFF)
    write(register + RING_HIGH, address >> 32)
    write(register + RING_BYTES, descriptors * DESCRIPTOR_BYTES)
    write(register + RING_HEAD, 0)
    write(register + RING_TAIL, 0)
  end

  # QUEUES cards use a ring only once it is enabled; the card says so when
  # it is ready.
  def enable_ring(register)
    return unless @family == QUEUES

    write(register + RING_CONTROL, read(register + RING_CONTROL) | RING_ENABLE)
    deadline = HW.hw_ticks + 10
    nil while read(register + RING_CONTROL) & RING_ENABLE == 0 && HW.hw_ticks < deadline
  end
end
