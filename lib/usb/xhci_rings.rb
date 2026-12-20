# The rings an xHCI controller and its driver talk through. Every entry is a
# TRB (transfer request block) of four 32-bit words. The last word carries a
# cycle bit: the side that writes a ring flips the bit it writes each time it
# wraps around, so the reader knows a fresh entry from a stale one without
# any shared counter.

# One TRB read from the event ring.
class XhciEvent
  TRANSFER = 32
  COMMAND_DONE = 33
  PORT_CHANGE = 34

  SUCCESS = 1
  SHORT_PACKET = 13

  attr_reader :words

  def initialize(words)
    @words = words
  end

  def type = (@words[3] >> 10) & 0x3F
  def code = @words[2] >> 24
  def slot = @words[3] >> 24
  # the endpoint's context index (1 is the control endpoint)
  def endpoint = (@words[3] >> 16) & 0x1F
  # the TRB this event is about: a command, or the last TRB of a transfer
  def pointer = @words[0] | (@words[1] << 32)
  # bytes of a transfer that did not happen (a short packet)
  def bytes_left = @words[2] & 0xFFFFFF
  def port = @words[0] >> 24
  def ok? = [SUCCESS, SHORT_PACKET].include?(code)
end

# A ring the driver writes and the controller reads: the command ring, or one
# endpoint's transfer ring. Its last TRB links back to the first.
class TrbRing
  TRBS = 256
  TRB_BYTES = 16
  LINK = 6
  TOGGLE_CYCLE = 2

  attr_reader :base

  def initialize
    @base = UsbMemory.page # TRBS * TRB_BYTES
    @index = 0
    @cycle = 1
    HW.hw_poke64(@base + ((TRBS - 1) * TRB_BYTES), @base) if @base != 0
  end

  def allocated? = @base != 0

  # the ring's page, for the next device (this one's slot is disabled)
  def release
    UsbMemory.give_back(@base)
    @base = 0
  end

  # where the controller starts reading, with the cycle bit it expects
  def dequeue_pointer = @base | 1

  # the next free TRB, with the cycle bit of this lap: where an endpoint
  # resumes after an error
  def enqueue_pointer = (@base + (@index * TRB_BYTES)) | @cycle

  # Writes a TRB and returns its address. The word with the cycle bit comes
  # last: until it is written, the controller sees the old entry.
  def push(low, high, status, control)
    address = @base + (@index * TRB_BYTES)
    HW.hw_poke32(address, low & 0xFFFFFFFF)
    HW.hw_poke32(address + 4, high & 0xFFFFFFFF)
    HW.hw_poke32(address + 8, status & 0xFFFFFFFF)
    HW.hw_poke32(address + 12, (control & 0xFFFFFFFE) | @cycle)
    advance
    address
  end

  private

  # At the link TRB: hand it to the controller with this lap's cycle bit,
  # and start the next lap with the bit flipped.
  def advance
    @index += 1
    return if @index < TRBS - 1

    HW.hw_poke32(@base + (@index * TRB_BYTES) + 12, (LINK << 10) | TOGGLE_CYCLE | @cycle)
    @index = 0
    @cycle ^= 1
  end
end

# The ring the controller writes and the driver reads: command completions,
# finished transfers, ports that changed. One segment, described by a
# one-entry segment table.
class EventRing
  TRBS = 256
  TRB_BYTES = 16

  attr_reader :base, :table

  def initialize
    @base = HW.hw_dma(TRBS * TRB_BYTES)
    @table = HW.hw_dma(64)
    @index = 0
    @cycle = 1
    return if @base == 0 || @table == 0

    HW.hw_poke64(@table, @base)
    HW.hw_poke32(@table + 8, TRBS)
  end

  def allocated? = @base != 0 && @table != 0

  def size = TRBS

  # Has the controller written the entry we are at?
  def waiting? = (HW.hw_peek32(@base + (@index * TRB_BYTES) + 12) & 1) == @cycle

  # takes the entry we are at; call only when waiting?
  def take
    address = @base + (@index * TRB_BYTES)
    words = [HW.hw_peek32(address), HW.hw_peek32(address + 4), HW.hw_peek32(address + 8), HW.hw_peek32(address + 12)]
    @index += 1
    if @index == TRBS
      @index = 0
      @cycle ^= 1
    end
    XhciEvent.new(words)
  end

  # how far we have read, for the controller's dequeue register
  def read_pointer = @base + (@index * TRB_BYTES)
end
