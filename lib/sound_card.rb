# What Music and the synthesizer need from a sound card, and what the
# drivers share: a ring of 32 buffers of 16-bit stereo PCM, filled one buffer
# of mono samples at a time, a few tenths of a second ahead.
#
# SoundCard.shared picks the card: the AC97 (QEMU's default, VirtualBox, the
# browser port), else an Intel High Definition Audio controller (modern PCs).
# Without either, the AC97 driver keeps time with the timer instead, so a
# player behaves the same, only silently.
#
# A driver keeps a copy of every buffer's mono samples in a Ruby Array, for
# visualizers. Where a card reports only how far it played (HD Audio), this
# class counts the frames played and works out the rest from them; the
# silent card counts them by the clock.
class SoundCard
  BUFFERS = 32
  BUFFER_BYTES = 4096
  CARD_FRAMES_PER_BUFFER = BUFFER_BYTES / 4 # a frame: left and right, 16 bits each

  # buffers to queue before the engine starts, and seconds of sound to keep ahead
  PREFILL_BUFFERS = 3
  LEAD_TENTHS = 7 # enough to ride out a full window redraw under emulation

  SILENT_RATE = 22_050 # what the silent card plays at
  FULL_GAIN = 256 # of the software volume, for cards without a volume control

  # There is one card and 16 MB of DMA memory: every player shares this driver.
  def self.shared
    @shared ||= choose
  end

  # the first card a driver here knows, or the silent AC97 driver
  def self.choose
    ac97 = AC97.new
    return ac97 if ac97.present?

    hd_audio = HDAudio.new
    return hd_audio if hd_audio.present?

    ac97
  end

  # the app playing now: one app at a time has the card
  attr_accessor :owner
  attr_reader :volume_percent

  def initialize
    @owner = nil
    @present = false
    @buffers = 0
    @card_rate = SILENT_RATE
    @repeat = 1
    @volume_percent = 80
    @software_gain = FULL_GAIN
    @recent = Array.new(BUFFERS * samples_per_buffer, 0)
    @running = false
    @last_index = BUFFERS - 1
    @submitted = 0
    @played_frames = 0
    @clock_at = HW.hw_ticks
  end

  def present? = @present

  # Callers render at the sample rate; at 44.1 and 48 kHz every sample plays twice.
  def sample_rate = @card_rate / @repeat
  def samples_per_buffer = CARD_FRAMES_PER_BUFFER / @repeat

  def description = 'No sound card'

  # The card's own volume where it has one: heard at once, also for the
  # sound that is already queued. 0 mutes.
  def volume_percent=(percent)
    @volume_percent = percent.clamp(0, 100)
    apply_volume
  end

  # Stops playing and forgets what was queued.
  def reset
    stop_card
    @running = false
    @last_index = BUFFERS - 1
    @submitted = 0
    @played_frames = 0
    @clock_at = HW.hw_ticks
  end

  # true while fewer buffers are queued than LEAD_TENTHS of a second
  def wants_samples? = queued_buffers < lead_buffers

  # Copies samples (samples_per_buffer mono Integers) into the next buffer
  # and hands it to the card.
  def submit(samples)
    index = (@last_index + 1) % BUFFERS
    remember(samples, index)
    copy_to_buffer(samples, @buffers + (index * BUFFER_BYTES)) if @present
    @last_index = index
    @submitted += 1
    buffer_queued(index)
    start if !@running && @submitted >= PREFILL_BUFFERS
  end

  # Starts a short queue that is still below the prefill.
  def flush_start
    start if !@running && @submitted > 0
  end

  # buffers given to the card and not finished yet, the one playing included
  def queued_buffers
    return 0 if @submitted == 0
    return [@submitted, BUFFERS].min unless @running

    running_queued_buffers
  end

  # samples (at sample_rate) submitted but not heard yet
  def pending_samples
    queued = queued_buffers
    return 0 if queued == 0

    (((queued - 1) * CARD_FRAMES_PER_BUFFER) + frames_left_in_current) / @repeat
  end

  # The first count mono samples (at most samples_per_buffer) of the buffer
  # the card plays now, into out: what a visualizer shows.
  def playing_samples(out, count)
    count = samples_per_buffer if count > samples_per_buffer
    first = playing_index * samples_per_buffer
    i = 0
    while i < count
      out[i] = @recent[first + i]
      i += 1
    end
    out
  end

  private

  # ---- what a card driver overrides ----

  def apply_volume; end
  def stop_card; end
  def start_card; end

  # the card was given the buffer at index
  def buffer_queued(_index); end

  # Brings @played_frames up to date: here by the clock, for the silent card.
  def count_played_frames = count_frames_by_clock

  def count_frames_by_clock
    now = HW.hw_ticks
    @played_frames += (now - @clock_at) * @card_rate / 100
    @clock_at = now
    total = submitted_frames
    @played_frames = total if @played_frames > total
  end

  # where the card says only how far it played: worked out from @played_frames
  def running_queued_buffers = counted_queued_buffers
  def frames_left_in_current = counted_frames_left
  def playing_index = counted_playing_index

  def counted_queued_buffers
    count_played_frames
    (submitted_frames - @played_frames + CARD_FRAMES_PER_BUFFER - 1) / CARD_FRAMES_PER_BUFFER
  end

  def counted_frames_left = CARD_FRAMES_PER_BUFFER - (@played_frames % CARD_FRAMES_PER_BUFFER)
  def counted_playing_index = (@played_frames / CARD_FRAMES_PER_BUFFER) % BUFFERS

  # ---- shared by the drivers ----

  # The card plays card_rate frames a second; from 44.1 kHz on, every sample
  # plays twice, so the synthesizer renders half as many.
  def use_rate(card_rate)
    @card_rate = card_rate
    @repeat = card_rate >= 44_100 ? 2 : 1
    @recent = Array.new(BUFFERS * samples_per_buffer, 0)
  end

  def submitted_frames = @submitted * CARD_FRAMES_PER_BUFFER

  def lead_buffers = [(@card_rate * LEAD_TENTHS / 10 / CARD_FRAMES_PER_BUFFER) + 1, BUFFERS - 2].min

  def start
    @running = true
    @clock_at = HW.hw_ticks
    start_card if @present
  end

  def remember(samples, index)
    count = samples_per_buffer
    first = index * count
    i = 0
    while i < count
      @recent[first + i] = samples[i]
      i += 1
    end
  end

  # each mono sample into both channels, twice when @repeat is 2
  def copy_to_buffer(samples, address)
    count = samples_per_buffer
    gain = @software_gain
    i = 0
    while i < count
      sample = gain == FULL_GAIN ? samples[i] : samples[i] * gain / FULL_GAIN
      sample &= 0xFFFF
      frame = sample | (sample << 16)
      HW.hw_poke32(address, frame)
      HW.hw_poke32(address + 4, frame) if @repeat == 2
      address += 4 * @repeat
      i += 1
    end
  end
end
