# Intel High Definition Audio (PCI class 04, subclass 03): the sound of
# nearly every PC since 2004, and QEMU's -device intel-hda, VirtualBox's
# "Intel HD Audio". Plays 16-bit stereo at 48 kHz (44.1 where a codec lacks
# 48) through one output stream, polled.
#
# The controller (HDALink) carries commands to the codecs (HDACodec), which
# find their own way from the output pins to a DAC. A PC may have several
# controllers: a graphics card's, which only feeds HDMI, comes without
# analog outputs, so the driver takes the first controller with some.
#
# The stream plays a ring of 32 buffers listed in a buffer descriptor list,
# around and around: unlike the AC97 it doesn't stop after the last buffer
# given. So the driver counts the frames played from the stream's position
# (LPIB), clears every buffer once it was played, so running past the end
# plays silence, and stops the stream when it ran out.
class HDAudio < SoundCard
  AUDIO = 0x04
  HD_AUDIO = 0x03
  INTEL = 0x8086
  AMD = 0x1022
  REGISTER_BYTES = 0x4000

  # PCI configuration registers that make the controller's memory reads see
  # what the processor wrote ("snooping"); Linux sets them the same way
  INTEL_TRAFFIC_CLASS = 0x44 # TCSEL: class 0 cures static on some codecs
  INTEL_DEVICE_CONTROL = 0x78 # bit 11 allows reads that skip the caches
  INTEL_NO_SNOOP = 1 << 11
  AMD_MISC_CONTROL = 0x40 # byte 0x42, bit 1: snoop
  AMD_SNOOP = 0x02 << 16

  # PCI power management: firmware may leave a controller it didn't use asleep (D3)
  HAS_CAPABILITY_LIST = 1 << 20 # in the status half of register 4
  FIRST_CAPABILITY = 0x34
  POWER_MANAGEMENT = 0x01
  POWER_STATE_BITS = 0x03 # in the control register after the capability's header; 0 is D0
  WAKE_TICKS = 2 # the spec asks for 10 ms from D3 to D0

  GLOBAL_CAPABILITIES = 0x00
  STREAMS = 0x80
  STREAM_BYTES = 0x20
  # in a stream descriptor
  STREAM_CONTROL = 0x00
  STREAM_TAG_BYTE = 0x02 # bits 4-7: the stream's number on the link
  STREAM_STATUS = 0x03
  POSITION = 0x04 # LPIB: bytes read in the ring
  RING_LENGTH = 0x08
  LAST_VALID = 0x0C
  STREAM_FORMAT = 0x12
  DESCRIPTOR_LIST = 0x18 # low, then high at 0x1C

  STREAM_RESET = 0x01
  STREAM_RUN = 0x02
  STATUS_CLEAR_BITS = 0x1C
  STREAM_TAG = 1

  # 16 bits, 2 channels; bit 14 picks 44.1 kHz over 48
  FORMAT_48000 = 0x0011
  FORMAT_44100 = 0x4011

  CODEC_VENDORS = { 0x10EC => 'Realtek', 0x14F1 => 'Conexant', 0x111D => 'IDT', 0x8384 => 'SigmaTel',
                    0x11D4 => 'Analog Devices', 0x1106 => 'VIA', 0x1013 => 'Cirrus Logic', 0x1AF4 => 'QEMU',
                    0x8086 => 'Intel', 0x10DE => 'NVIDIA', 0x1002 => 'AMD' }.freeze

  DESCRIPTOR_BYTES = 16
  RING_BYTES = BUFFERS * BUFFER_BYTES
  RING_FRAMES = RING_BYTES / 4
  STREAM_TICKS = 10

  # every HD Audio controller, on any bus
  def self.controllers = PCI.all_of_subclass((AUDIO << 8) | HD_AUDIO)

  def initialize
    super
    @registers = 0
    @stream = 0
    @descriptors = 0
    @format = FORMAT_48000
    @last_position = 0
    @silenced = 0 # buffers counted from the start that are cleared after playing
    @codecs = []
    @link = HDALink.new
    @present = controller_found?
    use_rate(@format == FORMAT_48000 ? 48_000 : 44_100) if @present
    self.volume_percent = @volume_percent
    reset
  end

  def description
    return 'No sound card' unless @present

    "HD Audio, #{@codecs.map { |codec| codec_name(codec.vendor_id) }.join(' + ')}, #{@card_rate} Hz"
  end

  private

  def controller_found?
    controllers = HDAudio.controllers
    return false if controllers.empty?

    allocate_dma_memory
    return false unless dma_memory?

    controllers.each { |device| return true if controller_ready?(device) }
    false
  end

  # 128 KB of sound, the descriptor list and the command rings
  def allocate_dma_memory
    @buffers = HW.hw_dma(RING_BYTES)
    @descriptors = HW.hw_dma(BUFFERS * DESCRIPTOR_BYTES)
    @link.allocate_memory
  end

  def dma_memory? = @buffers != 0 && @descriptors != 0 && @link.memory?

  # Sets up the controller at device: true when a codec on it has outputs
  def controller_ready?(device)
    wake_up(device)
    registers = register_address(device)
    return false if registers == 0

    PCI.enable(device)
    allow_snooping(device)
    @registers = HW.hw_map(registers, REGISTER_BYTES)
    codecs = codecs_with_outputs(@link.start(@registers))
    log_controller(device, codecs)
    if codecs.empty? || output_stream == 0
      @link.stop
      return false
    end

    @codecs = codecs
    @stream = output_stream
    @format = FORMAT_44100 unless codecs.all?(&:plays_48000?)
    codecs.each { |codec| codec.connect(STREAM_TAG, @format) }
    fill_descriptors
    true
  end

  # puts the controller in power state D0, by its power management capability
  def wake_up(device)
    return if (PCI.read(device, 4) & HAS_CAPABILITY_LIST) == 0

    at = PCI.read(device, FIRST_CAPABILITY) & 0xFC
    hops = 0
    while at != 0 && hops < 48 # the list is short; the limit ends a broken one
      header = PCI.read(device, at)
      return leave_sleep(device, at + 4) if (header & 0xFF) == POWER_MANAGEMENT

      at = (header >> 8) & 0xFC
      hops += 1
    end
  end

  def leave_sleep(device, control)
    state = PCI.read(device, control)
    return if (state & POWER_STATE_BITS) == 0

    PCI.write(device, control, state & ~POWER_STATE_BITS & 0xFFFFFFFF)
    deadline = HW.hw_ticks + WAKE_TICKS
    polls = 0
    polls += 1 while HW.hw_ticks < deadline && polls < HDALink::MAX_POLLS
  end

  # the controller's memory: BAR 0, 32 or 64 bits wide; 0 when unassigned
  def register_address(device) = PCI.memory_region(device, 0)

  def allow_snooping(device)
    vendor = PCI.read(device, 0) & 0xFFFF
    if vendor == INTEL
      PCI.write(device, INTEL_TRAFFIC_CLASS, PCI.read(device, INTEL_TRAFFIC_CLASS) & ~7 & 0xFFFFFFFF)
      PCI.write(device, INTEL_DEVICE_CONTROL, PCI.read(device, INTEL_DEVICE_CONTROL) & ~INTEL_NO_SNOOP & 0xFFFFFFFF)
    elsif vendor == AMD
      PCI.write(device, AMD_MISC_CONTROL, PCI.read(device, AMD_MISC_CONTROL) | AMD_SNOOP)
    end
  end

  def codecs_with_outputs(addresses)
    codecs = []
    addresses.each do |address|
      codec = HDACodec.new(@link, address)
      codecs << codec if codec.finds_outputs?
    end
    codecs
  end

  # the first output stream's descriptor: after the input streams
  def output_stream
    capabilities = @link.read16(GLOBAL_CAPABILITIES)
    inputs = (capabilities >> 8) & 0xF
    outputs = (capabilities >> 12) & 0xF
    return 0 if outputs == 0 || capabilities == 0xFFFF

    STREAMS + (inputs * STREAM_BYTES)
  end

  def log_controller(device, codecs)
    Serial.log format('hd audio: %02x:%02x.%d, %s', device >> 8, (device >> 3) & 31, device & 7,
                      codecs.empty? ? 'no codec with outputs' : "codecs at #{codecs.map(&:address).join(' ')}")
    codecs.each do |codec|
      Serial.log "hd audio: codec #{codec.address} #{codec_name(codec.vendor_id)}: #{codec.path_summary}"
    end
  end

  def codec_name(vendor_id)
    vendor = vendor_id >> 16
    format('%s %04x:%04x', CODEC_VENDORS.fetch(vendor, 'codec'), vendor, vendor_id & 0xFFFF)
  end

  # each descriptor: the buffer's physical address (hw_dma memory is mapped
  # one to one), its length in bytes, and no interrupt
  def fill_descriptors
    BUFFERS.times do |index|
      entry = @descriptors + (index * DESCRIPTOR_BYTES)
      HW.hw_poke64(entry, @buffers + (index * BUFFER_BYTES))
      HW.hw_poke32(entry + 8, BUFFER_BYTES)
      HW.hw_poke32(entry + 12, 0)
    end
  end

  def stream_read8(offset) = @link.read8(@stream + offset)
  def stream_write8(offset, value) = @link.write8(@stream + offset, value)

  # ---- SoundCard's hooks ----

  def apply_volume
    return unless @present

    @codecs.each { |codec| codec.apply_volume(@volume_percent) }
    hardware = @codecs.any?(&:volume_control?)
    # without an amplifier to turn, the samples get quieter; squared, as with the AC97
    @software_gain = hardware ? FULL_GAIN : FULL_GAIN * @volume_percent * @volume_percent / 10_000
  end

  # Stops the stream and sets it up afresh: the position back at the first
  # buffer, all buffers silent.
  def stop_card
    @last_position = 0
    @silenced = 0
    return unless @present

    stream_write8(STREAM_CONTROL, 0)
    @link.bits_in_time?(@stream + STREAM_CONTROL, STREAM_RUN, 0, STREAM_TICKS)
    stream_write8(STREAM_CONTROL, STREAM_RESET)
    @link.bits_in_time?(@stream + STREAM_CONTROL, STREAM_RESET, STREAM_RESET, STREAM_TICKS)
    stream_write8(STREAM_CONTROL, 0)
    @link.bits_in_time?(@stream + STREAM_CONTROL, STREAM_RESET, 0, STREAM_TICKS)
    clear_buffers
    program_stream
  end

  def program_stream
    stream_write8(STREAM_TAG_BYTE, STREAM_TAG << 4)
    @link.write32(@stream + RING_LENGTH, RING_BYTES)
    @link.write16(@stream + LAST_VALID, BUFFERS - 1)
    @link.write16(@stream + STREAM_FORMAT, @format)
    @link.write32(@stream + DESCRIPTOR_LIST, @descriptors & 0xFFFFFFFF)
    @link.write32(@stream + DESCRIPTOR_LIST + 4, @descriptors >> 32)
  end

  def clear_buffers
    address = @buffers
    while address < @buffers + RING_BYTES
      HW.hw_poke64(address, 0)
      address += 8
    end
  end

  def start_card
    stream_write8(STREAM_STATUS, STATUS_CLEAR_BITS)
    stream_write8(STREAM_CONTROL, STREAM_RUN)
  end

  # The position goes around the ring. Between two looks it may have gone
  # around more than once, when the system was busy: the timer tells how
  # many times.
  def count_played_frames
    return count_frames_by_clock unless @present

    position = @link.read32(@stream + POSITION) % RING_BYTES
    now = HW.hw_ticks
    moved = ((position - @last_position) % RING_BYTES) / 4
    expected = (now - @clock_at) * @card_rate / 100
    laps = (expected - moved + (RING_FRAMES / 2)) / RING_FRAMES
    @played_frames += moved + (laps > 0 ? laps * RING_FRAMES : 0)
    @last_position = position
    @clock_at = now
    silence_played_buffers
    reset if @played_frames >= submitted_frames # ran out: stop before it plays the ring again
  end

  # clears each buffer that finished playing, so the ring plays silence where nothing new came
  def silence_played_buffers
    finished = [@played_frames / CARD_FRAMES_PER_BUFFER, @submitted].min
    @silenced = finished - BUFFERS if @silenced < finished - BUFFERS
    while @silenced < finished
      clear_buffer(@silenced % BUFFERS)
      @silenced += 1
    end
  end

  def clear_buffer(index)
    address = @buffers + (index * BUFFER_BYTES)
    last = address + BUFFER_BYTES
    while address < last
      HW.hw_poke64(address, 0)
      address += 8
    end
  end
end
