require_relative '../lib/sound_card'
require_relative '../lib/ac97'
require_relative '../lib/hda_link'
require_relative '../lib/hda_codec'
require_relative '../lib/hd_audio'
require_relative '../lib/synth'
require_relative '../lib/songs'

# Music: a player for the synthesizer's songs, through the sound card driver.
# A scheduler task renders the sound a few buffers ahead, so it keeps
# playing while the window is minimized (minimized windows get no tick).
# The volume is the card's own, so a change is heard at once.
# The window is drawn again only when something changed, or about 12 times
# a second while the visualizer moves.
class Music < App
  MARGIN = 16
  PLAYLIST_W = 250
  ROW_H = 52
  ART = 176
  BARS = 28
  REDRAW_TICKS = 8 # 100 ticks a second
  COMPACT_W = 600 # narrower than this, the playlist is hidden
  VOLUME_W = 100
  SKIP_BACK_SECONDS = 3 # ⏮ restarts the song when it played longer than this
  ORDERS = ['Repeat all', 'Repeat one', 'Shuffle'].freeze
  REPEAT_ALL = 0
  REPEAT_ONE = 1
  SHUFFLE = 2
  ORDER_W = 104
  PLAYLIST_TOP = MARGIN + 50

  def title = 'Music'
  def icon_glyph = '♫'
  def icon_color = 0xFFFF5E7E
  def initial_size = [790, 452]

  def initialize
    super
    @song_index = 0
    @playing = false
    @sound_task_pid = 0
    @order = REPEAT_ALL
    @shuffle_seed = Port.ticks + 1
    @playlist_first = 0
    @resume_at = 0
    @hot = ''
    @pressed = ''
    @hot_row = -1
    @scrub_percent = -1
    @redraw_at = 0
    @samples = []
    @covers = {}
  end

  # ---- the sound ----

  def driver = SoundCard.shared

  def synth
    unless @synth
      @synth = Synth.new(driver.sample_rate)
      @synth.load(Songs.all[@song_index])
      @samples = Array.new(driver.samples_per_buffer, 0)
    end
    @synth
  end

  def song = Songs.all[@song_index]

  # made when first shown: it asks the sound card for its sample rate
  def spectrum
    @spectrum ||= Spectrum.new(BARS, driver.sample_rate)
  end

  # Moves the visualizer: the bars follow the sound while playing and
  # fall to rest after a pause.
  def tick
    return if Port.ticks < @redraw_at
    return unless @playing || spectrum.moving?

    @redraw_at = Port.ticks + REDRAW_TICKS
    return pause if @playing && !sound_task_alive? # ended from outside (System Monitor)

    @playing ? spectrum.measure(driver) : spectrum.decay
    invalidate
  end

  def sound_task_alive? = RubyOS.sched.tasks.any? { |task| task.pid == @sound_task_pid }

  def start_sound_task
    return if sound_task_alive?

    @sound_task_pid = RubyOS.sched.spawn('music') { run_sound_task }
  end

  # The task ends when playing stops; play starts it again. An error in
  # the synthesizer stops the music with a message, and play works again.
  def run_sound_task
    while @playing
      feed_sound_card
      song_ended if synth.finished? && driver.queued_buffers == 0
      Fiber.yield
    end
  rescue StandardError => e
    Serial.log "music: #{e.class}: #{e.message}"
    pause
    wm.notify("Music stopped: #{e.message}")
  end

  def feed_sound_card
    # The task may get only one step per desktop frame, and a frame can
    # take half a second under emulation: fill the whole lead each time.
    while driver.wants_samples? && !synth.finished?
      synth.render(@samples, @samples.size)
      driver.submit(@samples)
    end
    driver.flush_start if synth.finished?
  end

  def play
    driver.owner&.pause unless driver.owner == self
    driver.owner = self
    driver.reset
    synth.seek(@resume_at)
    @playing = true
    @redraw_at = 0
    start_sound_task
    invalidate
  end

  def pause
    @resume_at = elapsed_samples
    @playing = false
    if driver.owner == self
      driver.reset
      driver.owner = nil
    end
    invalidate
  end

  def toggle_play = @playing ? pause : play

  # the song's sample the listener hears now
  def elapsed_samples
    return @resume_at unless @playing

    (synth.position - driver.pending_samples).clamp(0, synth.length)
  end

  def choose_song(index)
    was_playing = @playing
    pause if was_playing
    @song_index = index % Songs.all.size
    synth.load(song)
    @resume_at = 0
    spectrum.clear
    show_current_row
    was_playing ? play : invalidate
  end

  def next_song = choose_song(@song_index + 1)

  # what plays after a song, by the order chosen
  def song_ended
    case @order
    when REPEAT_ONE then choose_song(@song_index)
    when SHUFFLE then choose_song(another_song)
    else next_song
    end
  end

  # a song picked by chance, not the one that just played
  def another_song
    @shuffle_seed = ((@shuffle_seed * 1_103_515_245) + 12_345) & 0x7FFFFFFF
    (@song_index + 1 + ((@shuffle_seed >> 8) % (Songs.all.size - 1))) % Songs.all.size
  end

  def next_order
    @order = (@order + 1) % ORDERS.size
    invalidate
  end

  def previous_song
    if elapsed_samples > SKIP_BACK_SECONDS * synth.sample_rate
      seek_to(0)
    else
      choose_song(@song_index - 1)
    end
  end

  def seek_to(sample)
    @resume_at = sample.clamp(0, synth.length)
    @playing ? play : invalidate
  end

  def volume = driver.volume_percent

  def volume=(percent)
    driver.volume_percent = percent
    invalidate
  end

  def closed
    pause if @playing
  end

  # ---- layout: a small window loses the playlist, then the cover and
  # the visualizer, then the song's name; the buttons stay ----

  def compact? = width < COMPACT_W
  def main_w = compact? ? width - (2 * MARGIN) : width - (3 * MARGIN) - PLAYLIST_W
  def playlist_x = width - MARGIN - PLAYLIST_W
  def cover_shown? = height >= 330 && main_w >= 330
  def info_shown? = height >= 230
  def info_x = cover_shown? ? MARGIN + ART + 24 : MARGIN
  def visualizer_rect = [MARGIN, MARGIN + ART + 16, main_w, progress_y - ART - (3 * MARGIN)]
  def visualizer_fits? = cover_shown? && visualizer_rect[3] >= 48 && spectrum.bar_w(visualizer_rect[2]) >= 2
  def progress_y = height - 116
  # the centre line of the buttons
  def controls_y = height - 48
  def controls_x = MARGIN + (main_w / 2)
  # beside the buttons when there is room; the keys and the wheel work anyway
  def volume_shown? = main_w >= 400
  def order_shown? = main_w >= 440
  def volume_rect = [MARGIN + main_w - VOLUME_W - 10, controls_y - 3, VOLUME_W, 6]
  def order_rect = [MARGIN, controls_y - 14, ORDER_W, 28]
  def row_y(index) = PLAYLIST_TOP + ((index - @playlist_first) * ROW_H)
  def playlist_rows = [(height - MARGIN - PLAYLIST_TOP - 8) / ROW_H, 1].max

  def button_at(x, y)
    return 'progress' if y >= progress_y + 10 && y < progress_y + 34 && x >= MARGIN && x < MARGIN + main_w
    return 'volume' if on_volume?(x, y)
    return 'order' if order_shown? && UI.inside?(order_rect, x, y)
    return '' if (y - controls_y).abs >= 24

    offset = x - controls_x
    return 'previous' if (offset + 64).abs < 24
    return 'play' if offset.abs < 28
    return 'next' if (offset - 64).abs < 24

    ''
  end

  def on_volume?(x, y)
    left = volume_rect[0]
    volume_shown? && (y - controls_y).abs < 14 && x >= left - 6 && x < left + VOLUME_W + 6
  end

  def row_at(x, y)
    return -1 if compact? || x < playlist_x || x >= playlist_x + PLAYLIST_W || y < PLAYLIST_TOP

    index = @playlist_first + ((y - PLAYLIST_TOP) / ROW_H)
    index < Songs.all.size && index < @playlist_first + playlist_rows ? index : -1
  end

  def scroll_playlist(rows)
    @playlist_first = (@playlist_first + rows).clamp(0, [Songs.all.size - playlist_rows, 0].max)
    invalidate
  end

  # scrolls the playlist so that the song playing is in it
  def show_current_row
    @playlist_first = @song_index if @song_index < @playlist_first
    @playlist_first = @song_index - playlist_rows + 1 if @song_index >= @playlist_first + playlist_rows
    scroll_playlist(0)
  end

  def resized(_width, _height) = scroll_playlist(0)

  # ---- input ----

  def mouse(event)
    case event.kind
    when 'move' then hover(event.x, event.y)
    when 'leave' then hover(-1, -1)
    when 'down' then press(event.x, event.y)
    when 'drag' then drag(event.x)
    when 'up' then release(event.x, event.y)
    when 'wheel' then wheel(event)
    end
  end

  # the wheel scrolls the playlist under the pointer; elsewhere it is the volume
  def wheel(event)
    if !compact? && event.x >= playlist_x
      scroll_playlist(event.wheel)
    else
      self.volume = volume - (event.wheel * 5)
    end
  end

  def hover(x, y)
    hot = button_at(x, y)
    row = row_at(x, y)
    return if hot == @hot && row == @hot_row

    @hot = hot
    @hot_row = row
    invalidate
  end

  def press(x, y)
    hover(x, y)
    @pressed = @hot
    row = row_at(x, y)
    choose_song_and_play(row) if row >= 0
    drag(x)
    invalidate
  end

  # the current song goes on where it is; another one starts from the top
  def choose_song_and_play(index)
    choose_song(index) unless index == @song_index
    play unless @playing
  end

  def drag(x)
    case @pressed
    when 'volume' then self.volume = (x - volume_rect[0]) * 100 / VOLUME_W
    when 'progress'
      @scrub_percent = ((x - MARGIN) * 1000 / main_w).clamp(0, 1000)
      invalidate
    end
  end

  def release(x, y)
    if @pressed == 'progress' && @scrub_percent >= 0
      seek_to(synth.length * @scrub_percent / 1000)
    elsif @pressed != '' && @pressed == button_at(x, y)
      click(@pressed)
    end
    @scrub_percent = -1
    @pressed = ''
    invalidate
  end

  def click(name)
    case name
    when 'previous' then previous_song
    when 'play' then toggle_play
    when 'next' then next_song
    when 'order' then next_order
    end
  end

  def key(event)
    case event.name
    when 'space', 'enter' then toggle_play
    when 'right' then next_song
    when 'left' then previous_song
    when 'up' then self.volume = volume + 5
    when 'down' then self.volume = volume - 5
    when 'r' then next_order
    end
  end

  # ---- drawing ----

  def backdrop
    state = backdrop_state
    return @backdrop if @backdrop && @backdrop_state == state

    @backdrop_state = state
    @backdrop = Canvas.new(width, height, Theme::WINDOW)
    paint_backdrop(@backdrop)
    @backdrop
  end

  def draw(canvas)
    canvas.draw(backdrop, 0, 0)
    spectrum.draw(canvas, visualizer_rect, song.colors) if visualizer_fits?
    draw_progress(canvas)
    draw_controls(canvas)
    draw_volume(canvas) if volume_shown?
    draw_order(canvas) if order_shown?
  end

  # what the backdrop shows; it is painted again when this changes
  def backdrop_state = "#{width}x#{height} #{@song_index} #{@playing} #{@hot_row} #{@playlist_first}"

  def paint_backdrop(canvas)
    draw_cover(canvas) if cover_shown?
    draw_song_info(canvas) if info_shown?
    canvas.rrect(*visualizer_rect, 10, Theme::PANEL) if visualizer_fits?
    draw_playlist(canvas) unless compact?
  end

  def draw_cover(c)
    c.shadow(MARGIN, MARGIN + 4, ART, ART, 14, 14, 90)
    c.blit_round(cover(@song_index), MARGIN, MARGIN, 14, 3)
  end

  # the name of the song, cut with an ellipsis where the window is narrow
  def draw_song_info(c)
    x = info_x
    room = MARGIN + main_w - x
    c.text(x, MARGIN + 10, @playing ? 'NOW PLAYING' : 'PAUSED', Theme::DIM, Gfx::SMALL)
    UI.text_fit(c, x, MARGIN + 30, song.title, room, Theme::TEXT, Gfx::TITLE)
    UI.text_fit(c, x, MARGIN + 62, song.composer, room, Theme::DIM)
    return unless cover_shown?

    voices = song.parts.size == 1 ? '1 voice' : "#{song.parts.size} voices"
    chip_x = draw_chip(c, x, MARGIN + 96, Wave::NAMES[song.parts[0].instrument.shape])
    chip_x = draw_chip(c, chip_x + 8, MARGIN + 96, "#{song.tempo} BPM")
    draw_chip(c, chip_x + 8, MARGIN + 96, voices) if chip_x + 80 < MARGIN + main_w
    draw_card_status(c, x, MARGIN + 140, room)
  end

  # the song's cover: its two colors, soft rings and a note, painted the
  # first time the song is shown (each takes most of a second under emulation)
  def cover(index)
    @covers[index] ||= paint_cover(Songs.all[index].colors)
  end

  def paint_cover(colors)
    art = Canvas.new(ART, ART, Theme::WINDOW)
    art.grad(0, 0, ART, ART, colors[0], colors[1])
    art.circle(ART - 30, 36, 70, 0x22FFFFFF)
    art.circle(24, ART - 10, 54, 0x18FFFFFF)
    art.circle(ART / 2, ART / 2, 46, 0x26000000)
    art.text_center(0, 0, ART, ART, '♫', 0xFFFFFFFF, Gfx::HUGE)
    art
  end

  # a rounded label; answers the x after it
  def draw_chip(c, x, y, label)
    w = c.text_w(label, Gfx::SMALL) + 20
    c.rrect(x, y, w, 24, 12, Theme::PANEL)
    c.text_center(x, y, w, 24, label, Theme::DIM, Gfx::SMALL)
    x + w
  end

  def draw_card_status(c, x, y, room)
    present = driver.present?
    c.circle(x + 4, y + 8, 4, present ? Theme::GREEN : Theme::YELLOW)
    UI.text_fit(c, x + 16, y, driver.description, room - 16, present ? Theme::DIM : Theme::YELLOW, Gfx::SMALL)
  end

  def draw_progress(c)
    y = progress_y
    elapsed = elapsed_samples
    total = synth.length
    elapsed = total * @scrub_percent / 1000 if @scrub_percent >= 0
    rate = synth.sample_rate
    c.text(MARGIN, y, clock(elapsed / rate), Theme::DIM, Gfx::SMALL)
    total_text = clock(total / rate)
    c.text(MARGIN + main_w - c.text_w(total_text, Gfx::SMALL), y, total_text, Theme::DIM, Gfx::SMALL)
    track_y = y + 22
    c.rrect(MARGIN, track_y, main_w, 6, 3, Theme::BORDER)
    done_w = total > 0 ? main_w * elapsed / total : 0
    c.rrect(MARGIN, track_y, done_w, 6, 3, Theme.accent) if done_w > 0
    c.circle(MARGIN + done_w, track_y + 3, 7, Theme::TEXT) if @hot == 'progress' || @pressed == 'progress'
  end

  def clock(seconds) = format('%d:%02d', seconds / 60, seconds % 60)

  def draw_controls(c)
    y = controls_y
    draw_round_button(c, controls_x - 64, y, 20, 'previous', primary: false)
    draw_skip_icon(c, controls_x - 64, y, -1)
    draw_round_button(c, controls_x, y, 26, 'play', primary: true)
    @playing ? draw_pause_icon(c, controls_x, y) : draw_play_icon(c, controls_x, y)
    draw_round_button(c, controls_x + 64, y, 20, 'next', primary: false)
    draw_skip_icon(c, controls_x + 64, y, 1)
  end

  def draw_round_button(c, cx, cy, radius, name, primary:)
    base = primary ? Theme.accent : Theme::PANEL
    color = base
    color = Gfx.mix(base, 0xFFFFFFFF, 0.14) if @hot == name
    color = Gfx.mix(base, 0xFF000000, 0.2) if @pressed == name && @hot == name
    c.circle(cx, cy, radius, color)
  end

  def draw_play_icon(c, cx, cy) = c.tri(cx - 6, cy - 10, cx - 6, cy + 10, cx + 11, cy, Theme::TEXT)

  def draw_pause_icon(c, cx, cy)
    c.rrect(cx - 8, cy - 9, 5, 18, 2, Theme::TEXT)
    c.rrect(cx + 3, cy - 9, 5, 18, 2, Theme::TEXT)
  end

  # a triangle and a bar; direction 1 points right (next), -1 left (previous)
  def draw_skip_icon(c, cx, cy, direction)
    tip = cx + (6 * direction)
    back = cx - (6 * direction)
    c.tri(back, cy - 7, back, cy + 7, tip, cy, Theme::TEXT)
    c.fill(direction > 0 ? tip : tip - 2, cy - 7, 2, 14, Theme::TEXT)
  end

  def draw_volume(c)
    x, y, w, h = volume_rect
    c.text(x - 22, y - 8, '♪', Theme::DIM)
    c.rrect(x, y, w, h, 3, Theme::BORDER)
    level_w = w * volume / 100
    c.rrect(x, y, level_w, h, 3, Theme::DIM) if level_w > 0
    knob = @hot == 'volume' || @pressed == 'volume' ? 7 : 5
    c.circle(x + level_w, y + 3, knob, Theme::TEXT)
  end

  # the order of the songs, as a chip left of the buttons: a click changes it
  def draw_order(c)
    x, y, w, h = order_rect
    lit = @hot == 'order'
    c.rrect(x, y, w, h, 14, lit ? Gfx.mix(Theme::PANEL, 0xFFFFFFFF, 0.1) : Theme::PANEL)
    c.text_center(x, y, w, h, ORDERS[@order], @order == REPEAT_ALL ? Theme::DIM : Theme::TEXT, Gfx::SMALL)
  end

  def draw_playlist(c)
    x = playlist_x
    c.rrect(x, MARGIN, PLAYLIST_W, height - (2 * MARGIN), 10, Theme::PANEL)
    c.text(x + 16, MARGIN + 14, 'Playlist', Theme::TEXT, Gfx::BOLD)
    count = "#{Songs.all.size} songs"
    c.text(x + PLAYLIST_W - 16 - c.text_w(count, Gfx::SMALL), MARGIN + 16, count, Theme::DIM, Gfx::SMALL)
    last = [@playlist_first + playlist_rows, Songs.all.size].min
    (@playlist_first...last).each { |index| draw_row(c, x + 8, row_y(index), Songs.all[index], index) }
    UI.scrollbar(c, x, PLAYLIST_TOP, PLAYLIST_W, playlist_rows * ROW_H, @playlist_first, playlist_rows, Songs.all.size)
  end

  def draw_row(c, x, y, entry, index)
    w = PLAYLIST_W - 16
    current = index == @song_index
    if current
      c.rrect(x, y, w, ROW_H - 4, 8, 0xFF30323F)
      c.rrect(x, y + 12, 3, ROW_H - 28, 1, Theme.accent)
    elsif index == @hot_row
      c.rrect(x, y, w, ROW_H - 4, 8, 0x12FFFFFF)
    end
    c.rrect(x + 10, y + 7, 34, 34, 7, entry.colors[0])
    c.text_center(x + 10, y + 7, 34, 34, current && @playing ? '♫' : '♪', 0xFFFFFFFF, Gfx::BOLD)
    length = clock(song_seconds(entry))
    length_x = x + w - 12 - c.text_w(length, Gfx::SMALL)
    title_color = current ? Theme::TEXT : Gfx.mix(Theme::TEXT, Theme::DIM, 0.4)
    UI.text_fit(c, x + 54, y + 7, entry.title, length_x - x - 62, title_color)
    UI.text_fit(c, x + 54, y + 26, entry.composer, w - 66, Theme::DIM, Gfx::SMALL)
    c.text(length_x, y + 9, length, Theme::FAINT, Gfx::SMALL)
  end

  # as the synthesizer counts: whole samples per sixteenth note
  def song_seconds(entry) = entry.steps * (synth.sample_rate * 15 / entry.tempo) / synth.sample_rate
end

# The visualizer of Music: the strength of some notes, log spaced from A2
# to A7, in the samples the card plays now (Goertzel's algorithm, integers).
class Spectrum
  SAMPLES = 512
  GAP = 4

  def initialize(bars, sample_rate)
    @bars = bars
    @levels = Array.new(bars, 0) # 0..1000
    @wave = Array.new(SAMPLES, 0)
    @coefficients = Array.new(bars) do |band|
      hertz = 110.0 * (2.0**(5.0 * band / (bars - 1)))
      (2.0 * Math.cos(2.0 * Math::PI * hertz / sample_rate) * 16_384).round
    end
  end

  def moving? = @levels.any?(&:positive?)
  def clear = @levels.fill(0)
  def bar_w(room) = (room - 32 - (GAP * (@bars - 1))) / @bars

  # the levels follow the sound: up at once, down slowly
  def measure(driver)
    driver.playing_samples(@wave, SAMPLES)
    band = 0
    while band < @bars
      level = band_level(@coefficients[band])
      @levels[band] = [level, @levels[band] * 3 / 4].max
      band += 1
    end
  end

  def decay
    @levels.map! { |level| level * 2 / 3 }
  end

  def draw(canvas, rect, colors)
    x, y, w, h = rect
    bar_w = bar_w(w)
    left = x + ((w - (bar_w * @bars) - (GAP * (@bars - 1))) / 2)
    floor = y + h - 14
    tallest = h - 28
    @bars.times do |band|
      bar_h = [tallest * @levels[band] / 1000, 4].max
      color = Gfx.mix(colors[0], colors[1], band.to_f / (@bars - 1))
      canvas.rrect(left + (band * (bar_w + GAP)), floor - bar_h, bar_w, bar_h, 3, color)
    end
  end

  private

  # 0..1000
  def band_level(coefficient)
    previous = 0
    before = 0
    i = 0
    while i < SAMPLES
      current = @wave[i] + ((coefficient * previous) >> 14) - before
      before = previous
      previous = current
      i += 1
    end
    power = (previous * previous) + (before * before) - (((coefficient * previous) >> 14) * before)
    amplitude = Integer.sqrt([power, 0].max) * 2 / SAMPLES
    [Integer.sqrt(amplitude * 160), 1000].min # 6250 and louder → 1000
  end
end
