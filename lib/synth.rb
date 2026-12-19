# A small synthesizer: wave tables, voices with an ADSR envelope, and a
# sequencer that plays songs (lib/songs.rb has the note data). Everything
# is integer math on whole blocks of samples, so it stays cheap under
# emulation.

# One cycle of each wave shape, in Wave::STEPS steps of amplitude ±AMPLITUDE.
module Wave
  STEPS = 256
  AMPLITUDE = 8000
  SINE = 0
  TRIANGLE = 1
  SQUARE = 2
  ORGAN = 3
  NAMES = ['Sine', 'Triangle', 'Soft square', 'Organ'].freeze

  def self.table(shape)
    @tables ||= [build(SINE), build(TRIANGLE), build(SQUARE), build(ORGAN)]
    @tables[shape]
  end

  def self.build(shape)
    table = []
    STEPS.times do |step|
      angle = 2.0 * Math::PI * step / STEPS
      table << (value_at(shape, angle, step) * AMPLITUDE).round
    end
    table
  end

  def self.value_at(shape, angle, step)
    case shape
    when TRIANGLE then step < STEPS / 2 ? (4.0 * step / STEPS) - 1.0 : 3.0 - (4.0 * step / STEPS)
    # a clipped sine: square-ish without the harshest overtones
    when SQUARE then (Math.sin(angle) * 3.0).clamp(-1.0, 1.0) * 0.8
    when ORGAN then (Math.sin(angle) * 0.6) + (Math.sin(angle * 2) * 0.25) + (Math.sin(angle * 3) * 0.15)
    else Math.sin(angle)
    end
  end
end

# How a track sounds: its wave and its envelope (times in milliseconds,
# sustain and gain in percent).
class Instrument
  attr_reader :shape, :attack_ms, :decay_ms, :sustain_percent, :release_ms, :gain_percent

  def initialize(shape, attack_ms, decay_ms, sustain_percent, release_ms, gain_percent)
    @shape = shape
    @attack_ms = attack_ms
    @decay_ms = decay_ms
    @sustain_percent = sustain_percent
    @release_ms = release_ms
    @gain_percent = gain_percent
  end
end

# One note at a time: a phase accumulator reading a wave table, shaped by
# the envelope. The phase has 24 bits; its top 8 bits index the table.
class Voice
  LEVEL_MAX = 1 << 20
  IDLE = 0
  ATTACK = 1
  DECAY = 2
  SUSTAIN = 3
  RELEASE = 4

  def initialize(instrument, sample_rate)
    @table = Wave.table(instrument.shape)
    @gain = instrument.gain_percent * 4096 / 100
    @attack_step = LEVEL_MAX / samples_for(instrument.attack_ms, sample_rate)
    @sustain = LEVEL_MAX * instrument.sustain_percent / 100
    @decay_step = [(LEVEL_MAX - @sustain) / samples_for(instrument.decay_ms, sample_rate), 1].max
    @release_step = [LEVEL_MAX / samples_for(instrument.release_ms, sample_rate), 1].max
    @attack_samples = LEVEL_MAX / [@attack_step, 1].max
    @decay_samples = (LEVEL_MAX - @sustain) / @decay_step
    @phase = 0
    @increment = 0
    @level = 0
    @stage = IDLE
  end

  def note_on(increment)
    @increment = increment
    @stage = ATTACK
  end

  # A note that began samples ago, as it sounds now: after a seek or a
  # pause the note goes on, instead of starting again from its attack.
  def note_resumed(increment, samples)
    @increment = increment
    @phase = (increment * samples) & 0xFFFFFF
    if samples < @attack_samples
      @level = samples * @attack_step
      @stage = ATTACK
    elsif samples < @attack_samples + @decay_samples
      @level = LEVEL_MAX - ((samples - @attack_samples) * @decay_step)
      @stage = DECAY
    else
      @level = @sustain
      @stage = SUSTAIN
    end
  end

  def note_off
    @stage = RELEASE unless @stage == IDLE
  end

  def silence
    @stage = IDLE
    @level = 0
  end

  # adds count samples of this voice to out, from index start
  def add_to(out, start, count)
    return if @stage == IDLE

    table = @table
    phase = @phase
    increment = @increment
    level = @level
    stage = @stage
    gain = @gain
    i = start
    stop = start + count
    while i < stop
      case stage
      when ATTACK
        level += @attack_step
        if level >= LEVEL_MAX
          level = LEVEL_MAX
          stage = DECAY
        end
      when DECAY
        level -= @decay_step
        if level <= @sustain
          level = @sustain
          stage = SUSTAIN
        end
      when RELEASE
        level -= @release_step
        if level <= 0
          level = 0
          stage = IDLE
          break
        end
      end
      out[i] += (table[phase >> 16] * (((level >> 8) * gain) >> 12)) >> 12
      phase = (phase + increment) & 0xFFFFFF
      i += 1
    end
    @phase = phase
    @level = level
    @stage = stage
  end

  private

  def samples_for(milliseconds, sample_rate) = [milliseconds * sample_rate / 1000, 1].max
end

# The notes of one part of a song: MIDI note numbers (REST for silence)
# and lengths in sixteenth notes.
class Part
  REST = -1

  attr_reader :instrument, :notes, :lengths

  def initialize(instrument, notes, lengths)
    @instrument = instrument
    @notes = notes
    @lengths = lengths
  end

  def steps = @lengths.sum
end

# A song: a title, a tempo in quarter notes per minute, its parts, and the
# two colors of its cover.
class Song
  attr_reader :title, :composer, :tempo, :parts, :colors

  def initialize(title, composer, tempo, colors, parts)
    @title = title
    @composer = composer
    @tempo = tempo
    @colors = colors
    @parts = parts
  end

  def steps = @parts.map(&:steps).max
end

# Plays one part on one voice: counts down to the end of the note's sound
# (the gate, a little shorter than the note) and to the next note.
class PartPlayer
  NEVER = 0x3FFFFFFF # fits in 32-bit signed Integer (wasm32) while staying hours away at 44.1 kHz
  GATE_EIGHTHS = 7 # a note sounds for 7/8 of its length, so repeated notes stay apart

  attr_reader :voice, :until_gate_off, :until_next_note

  def initialize(part, samples_per_step, sample_rate)
    @part = part
    @samples_per_step = samples_per_step
    @voice = Voice.new(part.instrument, sample_rate)
    @increments = Synth.note_increments(sample_rate)
    seek(0)
  end

  # silences the voice and moves to sample of the song
  def seek(sample)
    @voice.silence
    @index = 0
    start = 0
    while @index < @part.lengths.size
      length = @part.lengths[@index] * @samples_per_step
      return enter_note(sample - start, length) if sample < start + length

      start += length
      @index += 1
    end
    @until_gate_off = NEVER
    @until_next_note = NEVER
  end

  def until_change = [@until_gate_off, @until_next_note].min

  # count samples went by; nothing changed in between
  def advance(count)
    @until_gate_off -= count
    @until_next_note -= count
    if @until_gate_off == 0
      @voice.note_off
      @until_gate_off = NEVER
    end
    next_note if @until_next_note == 0
  end

  private

  def next_note
    @index += 1
    if @index < @part.lengths.size
      enter_note(0, @part.lengths[@index] * @samples_per_step)
    else
      @until_next_note = NEVER
    end
  end

  # starts the current note, offset samples into it
  def enter_note(offset, length)
    gate = length * GATE_EIGHTHS / 8
    note = @part.notes[@index]
    @until_next_note = length - offset
    if note == Part::REST || offset >= gate
      @until_gate_off = NEVER
    else
      offset == 0 ? @voice.note_on(@increments[note]) : @voice.note_resumed(@increments[note], offset)
      @until_gate_off = gate - offset
    end
  end
end

# Mixes the parts of a song into mono samples.
class Synth
  TAIL_MS = 400 # the last notes' release after the song's end

  attr_reader :sample_rate, :position, :length, :song
  attr_accessor :volume_percent

  # the phase increment of each MIDI note at this sample rate (there is one
  # sound card, so one rate)
  def self.note_increments(sample_rate)
    @note_increments ||= Array.new(128) do |note|
      hertz = 440.0 * (2.0**((note - 69) / 12.0))
      (hertz * (1 << 24) / sample_rate).round
    end
  end

  def initialize(sample_rate)
    @sample_rate = sample_rate
    @volume_percent = 70
    @players = []
    @position = 0
    @length = 0
    @song = nil
  end

  def load(song)
    @song = song
    samples_per_step = @sample_rate * 15 / song.tempo
    @players = song.parts.map { |part| PartPlayer.new(part, samples_per_step, @sample_rate) }
    @length = song.steps * samples_per_step
    @position = 0
  end

  def seek(sample)
    @position = sample.clamp(0, @length)
    @players.each { |player| player.seek(@position) }
  end

  def finished? = @position >= @length + (TAIL_MS * @sample_rate / 1000)

  def seconds_total = @length / @sample_rate

  # count mono samples into out (an Array), from index 0
  def render(out, count)
    out.fill(0, 0, count)
    done = 0
    while done < count
      chunk = [count - done, next_change].min
      @players.each do |player|
        player.voice.add_to(out, done, chunk)
        player.advance(chunk)
      end
      done += chunk
    end
    apply_volume(out, count)
    @position += count
    out
  end

  private

  def next_change
    nearest = PartPlayer::NEVER
    @players.each do |player|
      change = player.until_change
      nearest = change if change < nearest
    end
    nearest
  end

  # scales the mix by the volume and clips it to 16 bits
  def apply_volume(out, count)
    volume = @volume_percent * 512 / 100
    i = 0
    while i < count
      sample = (out[i] * volume) >> 8
      sample = 32_767 if sample > 32_767
      sample = -32_768 if sample < -32_768
      out[i] = sample
      i += 1
    end
  end
end
