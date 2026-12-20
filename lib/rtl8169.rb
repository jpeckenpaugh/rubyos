# The Realtek RTL8111/RTL8168 gigabit card, the most common one on desktop
# boards, and its PCI sister the RTL8169 (Linux: r8169). UNTESTED: neither
# QEMU nor VirtualBox emulates it, so this has never met one (see
# docs/NETWORK.md). It is written so that it cannot hold up the boot: every
# wait has a time limit, and a card that does not answer is left alone.
#
# Like Intel's cards it receives into a ring of descriptors and sends from a
# second ring. A descriptor is the card's while its OWN bit is set; the card
# clears it when it has filled or sent the buffer. Polled: no interrupt.
class Rtl8169 < NetworkCard
  VENDOR = 0x10EC
  IDS = [0x8168, 0x8161, 0x8169].freeze # not the 2.5-gigabit RTL8125, which differs
  NETWORK = 0x02 # the PCI class of network cards
  REGISTER_BYTES = 0x100

  # registers, from the start of the card's memory
  MAC_ADDRESS = 0x00
  MULTICAST = 0x08 # eight bytes
  TRANSMIT_RING = 0x20 # its lower half, then the upper at + 4
  COMMAND = 0x37
  TRANSMIT_POLL = 0x38
  INTERRUPT_MASK = 0x3C
  INTERRUPT_STATUS = 0x3E
  TRANSMIT_CONFIG = 0x40
  RECEIVE_CONFIG = 0x44
  CONFIG_LOCK = 0x50
  LONGEST_RECEIVED = 0xDA
  LONGEST_SENT = 0xEC # in units of 128 bytes
  RECEIVE_RING = 0xE4

  RESET = 0x10
  RECEIVER_ON = 0x08
  TRANSMITTER_ON = 0x04
  SEND_NOW = 0x40 # in TRANSMIT_POLL: look at the ring
  UNLOCK = 0xC0
  LOCK = 0x00
  NOT_ANSWERING = 0xFF # what a card that is gone or asleep reads

  # frames for this card, for groups and for everybody; no limit on the
  # card's reads of memory; receive and send settings as Linux makes them
  ACCEPT = 0x02 | 0x04 | 0x08
  RECEIVE_SETTINGS = ACCEPT | (7 << 8) | (1 << 14) | (1 << 15)
  TRANSMIT_SETTINGS = (7 << 8) | (3 << 24) | (1 << 7) # bursts, the usual gap, automatic FIFO

  DESCRIPTOR_BYTES = 16 # flags and length (4 bytes), VLAN (4), the buffer's address (8)
  BUFFER_BYTES = 2048
  RECEIVE_DESCRIPTORS = 32
  TRANSMIT_DESCRIPTORS = 8
  ADDRESS_AT = 8
  OWNED_BY_CARD = 1 << 31
  END_OF_RING = 1 << 30
  FIRST_PART = 1 << 29
  LAST_PART = 1 << 28
  RECEIVE_ERROR = 1 << 21
  LENGTH_MASK = 0x3FFF
  CHECKSUM_BYTES = 4

  def initialize
    super
    @device = PCI.find_any(VENDOR, IDS, NETWORK)
    @registers = 0
    @receive_ring = 0
    @receive_buffers = 0
    @receive_at = 0
    @transmit_ring = 0
    @transmit_buffers = 0
    @transmit_at = 0
    set_up_card if present?
  end

  def name = 'RTL8111/8168 (untested)'
  def present? = @device >= 0

  def receive
    return [] unless present?

    descriptor = @receive_ring + (@receive_at * DESCRIPTOR_BYTES)
    flags = HW.hw_peek32(descriptor)
    return [] if flags & OWNED_BY_CARD != 0

    frame = received_frame(flags)
    give_to_card(descriptor, @receive_at, RECEIVE_DESCRIPTORS, BUFFER_BYTES)
    @receive_at = (@receive_at + 1) % RECEIVE_DESCRIPTORS
    frame
  end

  def transmit(frame)
    return if !present? || frame.size > LONGEST_FRAME

    descriptor = @transmit_ring + (@transmit_at * DESCRIPTOR_BYTES)
    length = store_frame(@transmit_buffers + (@transmit_at * BUFFER_BYTES), frame)
    give_to_card(descriptor, @transmit_at, TRANSMIT_DESCRIPTORS, FIRST_PART | LAST_PART | length)
    @transmit_at = (@transmit_at + 1) % TRANSMIT_DESCRIPTORS
    HW.hw_poke8(@registers + TRANSMIT_POLL, SEND_NOW)
    wait_until_sent(descriptor)
  end

  private

  # a frame in several buffers, or one with an error, is dropped
  def received_frame(flags)
    whole = FIRST_PART | LAST_PART
    return [] if flags & whole != whole || flags & RECEIVE_ERROR != 0

    length = (flags & LENGTH_MASK) - CHECKSUM_BYTES
    return [] if length <= 0 || length > LONGEST_FRAME

    frame_at(@receive_buffers + (@receive_at * BUFFER_BYTES), length)
  end

  # The flags go last: the card may take the descriptor the moment its OWN
  # bit is set. The last descriptor says the ring ends there.
  def give_to_card(descriptor, index, descriptors, flags)
    last = index == descriptors - 1 ? END_OF_RING : 0
    HW.hw_poke32(descriptor + 4, 0)
    HW.hw_poke32(descriptor, (OWNED_BY_CARD | last | flags) & 0xFFFFFFFF)
  end

  def wait_until_sent(descriptor)
    deadline = HW.hw_ticks + 10
    nil while HW.hw_peek32(descriptor) & OWNED_BY_CARD != 0 && HW.hw_ticks < deadline
  end

  def read8(register) = HW.hw_peek8(@registers + register)
  def write8(register, value) = HW.hw_poke8(@registers + register, value)
  def write16(register, value) = HW.hw_poke16(@registers + register, value)
  def write32(register, value) = HW.hw_poke32(@registers + register, value)

  # The registers are in the card's first memory region, as Linux uses them
  # (the I/O ports have the same, but firmware need not give a card ports).
  # A card without the region, or one that does not answer, is left alone.
  def set_up_card
    address = PCI.memory_bar(@device)
    if address == 0
      @device = -1
      return
    end

    PCI.enable(@device)
    @registers = HW.hw_map(address, REGISTER_BYTES)
    if read8(COMMAND) == NOT_ANSWERING
      @device = -1
      return
    end

    reset
    @mac = Array.new(6) { |index| read8(MAC_ADDRESS + index) }
    start
  end

  # stops the card (firmware may have left it running) and resets it
  def reset
    write16(INTERRUPT_MASK, 0) # polled
    write16(INTERRUPT_STATUS, 0xFFFF)
    write8(COMMAND, RESET)
    deadline = HW.hw_ticks + 20
    nil while read8(COMMAND) & RESET != 0 && HW.hw_ticks < deadline
  end

  # in the order Linux uses: the rings while the settings are unlocked, then
  # the receiver and the transmitter, then what they take
  def start
    write8(CONFIG_LOCK, UNLOCK)
    set_up_rings
    write8(CONFIG_LOCK, LOCK)
    write8(COMMAND, RECEIVER_ON | TRANSMITTER_ON)
    write32(RECEIVE_CONFIG, RECEIVE_SETTINGS)
    write32(TRANSMIT_CONFIG, TRANSMIT_SETTINGS)
    write32(MULTICAST, 0)
    write32(MULTICAST + 4, 0)
  end

  # hw_dma memory is mapped one to one and zeroed, so its address is the one
  # the card needs
  def set_up_rings
    @receive_ring = HW.hw_dma(RECEIVE_DESCRIPTORS * DESCRIPTOR_BYTES)
    @receive_buffers = HW.hw_dma(RECEIVE_DESCRIPTORS * BUFFER_BYTES)
    @transmit_ring = HW.hw_dma(TRANSMIT_DESCRIPTORS * DESCRIPTOR_BYTES)
    @transmit_buffers = HW.hw_dma(TRANSMIT_DESCRIPTORS * BUFFER_BYTES)
    RECEIVE_DESCRIPTORS.times do |index|
      descriptor = @receive_ring + (index * DESCRIPTOR_BYTES)
      HW.hw_poke64(descriptor + ADDRESS_AT, @receive_buffers + (index * BUFFER_BYTES))
      give_to_card(descriptor, index, RECEIVE_DESCRIPTORS, BUFFER_BYTES)
    end
    TRANSMIT_DESCRIPTORS.times do |index|
      HW.hw_poke64(@transmit_ring + (index * DESCRIPTOR_BYTES) + ADDRESS_AT, @transmit_buffers + (index * BUFFER_BYTES))
    end
    # the last transmit descriptor ends the ring even while the driver owns it
    HW.hw_poke32(@transmit_ring + ((TRANSMIT_DESCRIPTORS - 1) * DESCRIPTOR_BYTES), END_OF_RING)
    write16(LONGEST_RECEIVED, BUFFER_BYTES)
    write8(LONGEST_SENT, 0x3F)
    point_at_ring(TRANSMIT_RING, @transmit_ring)
    point_at_ring(RECEIVE_RING, @receive_ring)
  end

  # the upper half first, as Linux does
  def point_at_ring(register, address)
    write32(register + 4, address >> 32)
    write32(register, address & 0xFFFFFFFF)
  end
end
