# The link of an Intel High Definition Audio controller: its reset, and the
# commands ("verbs") it carries to the codecs on the link and their answers.
#
# A command is one 32-bit word: the codec's address, the node (widget) in
# the codec, the verb and its payload. The controller reads commands from a
# ring in memory (the CORB) and writes the answers to a second ring (the
# RIRB). Controllers without working rings may still offer the immediate
# command registers, one command at a time; the link falls back to those.
# Everything is polled: the controller raises no interrupt.
class HDALink
  # registers, from the start of the controller's memory
  GLOBAL_CONTROL = 0x08
  WAKE_ENABLE = 0x0C
  CODEC_STATUS = 0x0E # STATESTS: a bit for each codec that answered the reset
  INTERRUPT_CONTROL = 0x20
  COMMAND_RING = 0x40 # CORB: base low, base high, write pointer, read pointer, control, size
  RESPONSE_RING = 0x50 # RIRB: base low, base high, write pointer, interrupt count, control, status, size
  RING_BASE_HIGH = 0x04
  RING_WRITE = 0x08
  COMMAND_READ = 0x0A
  RESPONSE_COUNT = 0x0A
  RING_CONTROL = 0x0C
  RESPONSE_STATUS = 0x0D
  RING_SIZE = 0x0E
  IMMEDIATE_COMMAND = 0x60
  IMMEDIATE_RESPONSE = 0x64
  IMMEDIATE_STATUS = 0x68

  CONTROLLER_RUNNING = 0x01 # GCTL.CRST: 0 holds the link in reset
  RING_RUN = 0x02
  POINTER_RESET = 0x8000
  RESPONSE_DONE = 0x05 # RIRBSTS: a response arrived, overrun; write 1 to clear
  UNSOLICITED = 0x10 # in a response's second word
  IMMEDIATE_BUSY = 0x01
  IMMEDIATE_VALID = 0x02
  ALL_CODECS = 0x7FFF

  RING_BYTES = 4096 # room for the largest rings: 256 commands of 4 bytes, 256 answers of 8
  RESPONSE_BYTES = 8

  # time limits, in ticks of 10 ms; the poll limits end a wait when the timer stands still
  RESET_TICKS = 10
  CODEC_WAKE_TICKS = 3 # the spec asks for 521 us; Linux waits a millisecond
  COMMAND_TICKS = 2
  MAX_POLLS = 2_000_000
  GIVE_UP_AFTER = 3 # timeouts, before the link counts as dead

  def initialize
    @registers = 0
    @command_ring = 0
    @response_ring = 0
    @command_entries = 256
    @response_entries = 256
    @command_at = 0
    @response_at = 0
    @immediate = false
    @timeouts = 0
  end

  # memory for the two rings, once; 0 when the DMA pool is used up
  def allocate_memory
    @command_ring = HW.hw_dma(RING_BYTES)
    @response_ring = HW.hw_dma(RING_BYTES)
  end

  def memory? = @command_ring != 0 && @response_ring != 0

  # Resets the controller whose registers are at registers and starts its
  # rings. Returns the codecs' addresses: [] when none answered.
  def start(registers)
    @registers = registers
    @immediate = false
    @timeouts = 0
    stop_rings
    reset_controller
    addresses = codec_addresses
    start_rings unless addresses.empty?
    addresses
  end

  # Holds the controller in reset, so it reads and writes no memory: for a
  # controller that turned out to have nothing to play on.
  def stop
    stop_rings
    write32(GLOBAL_CONTROL, read32(GLOBAL_CONTROL) & ~CONTROLLER_RUNNING & 0xFFFFFFFF)
  end

  # Sends one command and returns the codec's answer; 0 when none came in time.
  def command(codec, node, verb)
    return 0 if dead?

    word = ((codec & 0xF) << 28) | ((node & 0xFF) << 20) | (verb & 0xFFFFF)
    return immediate_command(word) if @immediate

    answer = ring_command(word)
    return answer if answer >= 0

    # The rings didn't answer: some controllers need the immediate registers.
    @immediate = true
    stop_rings
    immediate_command(word)
  end

  def dead? = @timeouts >= GIVE_UP_AFTER

  def read8(offset) = HW.hw_peek8(@registers + offset)
  def read16(offset) = HW.hw_peek16(@registers + offset)
  def read32(offset) = HW.hw_peek32(@registers + offset)
  def write8(offset, value) = HW.hw_poke8(@registers + offset, value)
  def write16(offset, value) = HW.hw_poke16(@registers + offset, value)
  def write32(offset, value) = HW.hw_poke32(@registers + offset, value)

  # Waits until the bits in mask of the 8-bit register read wanted; false
  # when they didn't within ticks.
  def bits_in_time?(offset, mask, wanted, ticks)
    deadline = HW.hw_ticks + ticks
    polls = 0
    while (read8(offset) & mask) != wanted
      return false if HW.hw_ticks >= deadline || polls >= MAX_POLLS

      polls += 1
    end
    true
  end

  private

  # Through reset and out again; the codecs announce themselves after it.
  def reset_controller
    write16(CODEC_STATUS, ALL_CODECS) # forget earlier announcements
    write32(GLOBAL_CONTROL, read32(GLOBAL_CONTROL) & ~CONTROLLER_RUNNING & 0xFFFFFFFF)
    bits_in_time?(GLOBAL_CONTROL, CONTROLLER_RUNNING, 0, RESET_TICKS)
    pause(2) # at least one whole tick; the spec asks for 100 us in reset
    write32(GLOBAL_CONTROL, read32(GLOBAL_CONTROL) | CONTROLLER_RUNNING)
    bits_in_time?(GLOBAL_CONTROL, CONTROLLER_RUNNING, CONTROLLER_RUNNING, RESET_TICKS)
    write32(INTERRUPT_CONTROL, 0) # polled
    write16(WAKE_ENABLE, 0)
    pause(CODEC_WAKE_TICKS)
  end

  def codec_addresses
    found = read16(CODEC_STATUS)
    addresses = []
    return addresses if found == 0xFFFF # the controller is gone

    15.times { |address| addresses << address if (found >> address) & 1 == 1 }
    addresses
  end

  # waits at least ticks - 1 ticks of the timer
  def pause(ticks)
    deadline = HW.hw_ticks + ticks
    polls = 0
    polls += 1 while HW.hw_ticks < deadline && polls < MAX_POLLS
  end

  def stop_rings
    write8(COMMAND_RING + RING_CONTROL, 0)
    write8(RESPONSE_RING + RING_CONTROL, 0)
    bits_in_time?(COMMAND_RING + RING_CONTROL, RING_RUN, 0, RESET_TICKS)
    bits_in_time?(RESPONSE_RING + RING_CONTROL, RING_RUN, 0, RESET_TICKS)
    nil
  end

  def start_rings
    @command_entries = choose_ring_size(COMMAND_RING)
    @response_entries = choose_ring_size(RESPONSE_RING)
    place_ring(COMMAND_RING, @command_ring)
    place_ring(RESPONSE_RING, @response_ring)
    reset_command_read_pointer
    write16(COMMAND_RING + RING_WRITE, 0)
    write16(RESPONSE_RING + RING_WRITE, POINTER_RESET)
    write16(RESPONSE_RING + RESPONSE_COUNT, 1)
    write8(RESPONSE_RING + RESPONSE_STATUS, RESPONSE_DONE)
    @command_at = 0
    @response_at = 0
    write8(COMMAND_RING + RING_CONTROL, RING_RUN)
    write8(RESPONSE_RING + RING_CONTROL, RING_RUN)
  end

  # The size register lists in its upper half which sizes the controller
  # has: 2, 16 or 256 entries. The largest one, set in its lower half.
  def choose_ring_size(ring)
    offered = read8(ring + RING_SIZE) >> 4
    code = 2
    code = 1 if offered != 0 && (offered & 4) == 0
    code = 0 if offered != 0 && (offered & 6) == 0
    write8(ring + RING_SIZE, (read8(ring + RING_SIZE) & 0xFC) | code)
    [2, 16, 256][code]
  end

  def place_ring(ring, address)
    write32(ring, address & 0xFFFFFFFF)
    write32(ring + RING_BASE_HIGH, address >> 32)
  end

  # Some controllers show the reset bit while it is set, some don't: wait
  # for it briefly, then clear it.
  def reset_command_read_pointer
    write16(COMMAND_RING + COMMAND_READ, POINTER_RESET)
    bits_in_time?(COMMAND_RING + COMMAND_READ + 1, 0x80, 0x80, 1)
    write16(COMMAND_RING + COMMAND_READ, 0)
    bits_in_time?(COMMAND_RING + COMMAND_READ + 1, 0x80, 0, RESET_TICKS)
    nil
  end

  # the answer, or -1 when none came in time
  def ring_command(word)
    @command_at = (@command_at + 1) % @command_entries
    HW.hw_poke32(@command_ring + (@command_at * 4), word)
    write16(COMMAND_RING + RING_WRITE, @command_at)
    deadline = HW.hw_ticks + COMMAND_TICKS
    polls = 0
    while HW.hw_ticks < deadline && polls < MAX_POLLS
      answer = next_response
      return answer if answer >= 0

      polls += 1
    end
    -1
  end

  # the next solicited answer in the response ring, or -1
  def next_response
    while (read16(RESPONSE_RING + RING_WRITE) & 0xFF) % @response_entries != @response_at
      @response_at = (@response_at + 1) % @response_entries
      entry = @response_ring + (@response_at * RESPONSE_BYTES)
      write8(RESPONSE_RING + RESPONSE_STATUS, RESPONSE_DONE) # lets the controller carry on
      next if (HW.hw_peek32(entry + 4) & UNSOLICITED) != 0

      return HW.hw_peek32(entry)
    end
    -1
  end

  def immediate_command(word)
    unless immediate_in_time?(IMMEDIATE_BUSY, 0)
      @timeouts += 1
      return 0
    end
    write16(IMMEDIATE_STATUS, IMMEDIATE_VALID) # clears an old answer
    write32(IMMEDIATE_COMMAND, word)
    write16(IMMEDIATE_STATUS, IMMEDIATE_BUSY)
    return read32(IMMEDIATE_RESPONSE) if immediate_in_time?(IMMEDIATE_VALID, IMMEDIATE_VALID)

    @timeouts += 1
    0
  end

  def immediate_in_time?(mask, wanted) = bits_in_time?(IMMEDIATE_STATUS, mask, wanted, COMMAND_TICKS)
end
