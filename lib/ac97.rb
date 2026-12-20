# The Intel AC97 sound card (PCI 8086:2415, QEMU's -device AC97), playing
# 16-bit stereo PCM through its bus master DMA engine.
#
# The card reads a ring of 32 buffers listed in a buffer descriptor list
# (BDL). It plays from the current index (CIV) up to the last valid index
# (LVI) and halts there until LVI moves on. A caller submits one buffer of
# mono samples at a time (SoundCard); the driver copies them to both channels.
#
# Without a card SoundCard keeps time with the timer instead.
class AC97 < SoundCard
  VENDOR = 0x8086
  DEVICE = 0x2415

  # the native audio mixer (NAM, BAR 0)
  MIXER_RESET = 0x00
  MASTER_VOLUME = 0x02
  PCM_OUT_VOLUME = 0x18
  EXTENDED_AUDIO_ID = 0x28
  EXTENDED_AUDIO_CONTROL = 0x2A
  FRONT_DAC_RATE = 0x2C
  VARIABLE_RATE = 1

  # the bus master (NABM, BAR 1): the PCM out box, and global registers
  PCM_OUT_BDBAR = 0x10
  PCM_OUT_CIV = 0x14
  PCM_OUT_LVI = 0x15
  PCM_OUT_STATUS = 0x16
  PCM_OUT_PICB = 0x18
  PCM_OUT_CONTROL = 0x1B
  GLOBAL_CONTROL = 0x2C
  GLOBAL_STATUS = 0x30

  CONTROL_RUN = 0x01
  CONTROL_RESET = 0x02
  STATUS_HALTED = 0x01
  STATUS_CLEAR_BITS = 0x1C # last valid buffer, completion, FIFO error: write 1 to clear
  COLD_RESET_DONE = 0x02
  CODEC_READY = 0x100
  BUFFER_UNDERRUN_SILENT = 0x4000_0000 # BUP: play zeros after the last buffer

  MUTE = 0x8000
  # The master volume register counts steps of attenuation, 0 (full) to 63.
  # Real codecs take 1.5 dB per step; QEMU's scales the sound linearly with
  # (63 - steps), so the percent is squared to make the slider feel even there.
  QUIETEST_STEP = 63

  PREFERRED_RATE = 22_050
  FIXED_RATE = 48_000

  def initialize
    super
    @device = PCI.find(VENDOR, DEVICE)
    @mixer = 0
    @bus_master = 0
    @descriptors = 0
    @present = @device >= 0
    allocate_dma_memory if @present
    @present &&= @buffers != 0 && @descriptors != 0 # the 16 MB DMA pool can run out
    set_up_card if @present
    self.volume_percent = @volume_percent
    reset
  end

  def description = @present ? "AC97 sound card, #{@card_rate} Hz" : 'No sound card'

  private

  def apply_volume
    return unless @present

    steps = QUIETEST_STEP - (QUIETEST_STEP * @volume_percent * @volume_percent / 10_000)
    level = @volume_percent == 0 ? MUTE : (steps << 8) | steps # left and right
    HW.hw_outw(@mixer + MASTER_VOLUME, level)
  end

  def stop_card
    return unless @present

    HW.hw_outb(@bus_master + PCM_OUT_CONTROL, 0)
    HW.hw_outb(@bus_master + PCM_OUT_CONTROL, CONTROL_RESET)
    wait_until_reset_done
    HW.hw_outl(@bus_master + PCM_OUT_BDBAR, @descriptors)
  end

  def buffer_queued(index)
    HW.hw_outb(@bus_master + PCM_OUT_LVI, index) if @present
  end

  def start_card
    HW.hw_outw(@bus_master + PCM_OUT_STATUS, STATUS_CLEAR_BITS)
    HW.hw_outb(@bus_master + PCM_OUT_CONTROL, CONTROL_RUN)
  end

  # 128 KB of sound and the descriptor list; 0 where the pool is used up
  def allocate_dma_memory
    @buffers = HW.hw_dma(BUFFERS * BUFFER_BYTES)
    @descriptors = HW.hw_dma(BUFFERS * 8)
  end

  def set_up_card
    PCI.enable(@device)
    @mixer = PCI.bar(@device, 0)
    @bus_master = PCI.bar(@device, 1)
    cold_reset
    HW.hw_outw(@mixer + MIXER_RESET, 1)
    HW.hw_outw(@mixer + MASTER_VOLUME, 0) # 0 dB, unmuted
    HW.hw_outw(@mixer + PCM_OUT_VOLUME, 0x0808) # 0 dB, unmuted
    use_rate(supported_rate)
    fill_descriptors
  end

  def cold_reset
    HW.hw_outl(@bus_master + GLOBAL_CONTROL, COLD_RESET_DONE)
    deadline = HW.hw_ticks + 20
    nil while (HW.hw_inl(@bus_master + GLOBAL_STATUS) & CODEC_READY) == 0 && HW.hw_ticks < deadline
  end

  # PREFERRED_RATE when the codec does variable rates, else 48 kHz
  def supported_rate
    return FIXED_RATE if (HW.hw_inw(@mixer + EXTENDED_AUDIO_ID) & VARIABLE_RATE) == 0

    control = HW.hw_inw(@mixer + EXTENDED_AUDIO_CONTROL)
    HW.hw_outw(@mixer + EXTENDED_AUDIO_CONTROL, control | VARIABLE_RATE)
    HW.hw_outw(@mixer + FRONT_DAC_RATE, PREFERRED_RATE)
    rate = HW.hw_inw(@mixer + FRONT_DAC_RATE)
    rate < 8000 ? FIXED_RATE : rate
  end

  # each descriptor: the buffer's physical address (hw_dma memory is mapped
  # one to one), then its length in 16-bit samples and the flags
  def fill_descriptors
    BUFFERS.times do |index|
      entry = @descriptors + (index * 8)
      HW.hw_poke32(entry, @buffers + (index * BUFFER_BYTES))
      HW.hw_poke32(entry + 4, (BUFFER_BYTES / 2) | BUFFER_UNDERRUN_SILENT)
    end
  end

  def wait_until_reset_done
    deadline = HW.hw_ticks + 10
    nil while (HW.hw_inb(@bus_master + PCM_OUT_CONTROL) & CONTROL_RESET) != 0 && HW.hw_ticks < deadline
  end

  # The card halts after the last valid buffer and starts again when LVI moves.
  def running_queued_buffers
    return counted_queued_buffers unless @present

    status = HW.hw_inw(@bus_master + PCM_OUT_STATUS)
    HW.hw_outw(@bus_master + PCM_OUT_STATUS, status & STATUS_CLEAR_BITS) if (status & STATUS_CLEAR_BITS) != 0
    return 0 if (status & STATUS_HALTED) != 0

    current = HW.hw_inb(@bus_master + PCM_OUT_CIV)
    [((@last_index - current) % BUFFERS) + 1, @submitted].min
  end

  def frames_left_in_current
    return counted_frames_left unless @present

    HW.hw_inw(@bus_master + PCM_OUT_PICB) / 2
  end

  def playing_index
    return counted_playing_index unless @present

    HW.hw_inb(@bus_master + PCM_OUT_CIV) % BUFFERS
  end
end
