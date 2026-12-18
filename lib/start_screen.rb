require_relative 'fade'
require_relative 'lodolite_gem'

# The small Start screen shown when a game window opens. It offers one plug
# button for a solo game, or one-player and two-player choices for a local
# versus game, and calls the app's start_game(players) method.
class StartScreen
  MODE_ONE = 1
  MODE_TWO = 2
  LABELS = ['1 Player (vs CPU)', '2 Player (2 human players)'].freeze
  SHORT_LABELS = %w[1P 2P].freeze
  SINGLE_LABELS = ['Start'].freeze
  TITLE_FADE = 25
  BUTTON_DELAY = 20
  BUTTON_STAGGER = 6
  BUTTON_FADE = 20
  HINT_FADE = 20
  FADE_OUT_TICKS = 14
  SCREEN_FADE_IN_TICKS = 16

  attr_reader :focus, :hot

  def initialize(app, subtitle = '', mode_count = 2)
    @app = app
    @subtitle = subtitle
    @mode_count = mode_count < 1 ? 1 : mode_count
    @gem = LodoliteGemIntro.new
    @intro = IntroFade.new
    @pending_mode = nil
    @fade_out_started_at = nil
    @open = true
    @focus = 0
    @hot = -1
  end

  def open? = @open
  def button_count = @mode_count

  def tick
    now = now_ticks
    if @pending_mode
      if now - @fade_out_started_at >= FADE_OUT_TICKS
        mode = @pending_mode
        @pending_mode = nil
        @fade_out_started_at = nil
        @app.start_game(mode)
        @app.begin_screen_fade_in(now)
        return true
      end
      @app.invalidate
      return true
    end

    changed = @intro.tick?(now, intro_total_ticks)
    if @gem.active?
      gem_changed = @gem.tick?(now)
      changed ||= gem_changed
    end
    @app.invalidate if changed
    changed
  end

  def intro_total_ticks
    button_end = BUTTON_DELAY + ((button_count - 1) * BUTTON_STAGGER) + BUTTON_FADE
    hint_end = BUTTON_DELAY + (button_count * BUTTON_STAGGER) + HINT_FADE
    [50, TITLE_FADE, button_end, hint_end].max
  end

  def open
    @open = true
    @gem = LodoliteGemIntro.new
    @intro = IntroFade.new
    @pending_mode = nil
    @fade_out_started_at = nil
    @focus = 0
    @hot = -1
    @app.invalidate
  end

  def close
    @open = false
    @hot = -1
    @app.invalidate
  end

  def key(event)
    return if @pending_mode

    case event.name
    when 'left', 'up' then move_focus(-1)
    when 'right', 'down', 'tab' then move_focus(1)
    when 'enter', 'space' then choose(@focus)
    when '1' then choose(0)
    when '2' then choose(1)
    end
  end

  def mouse(event)
    return if @pending_mode

    if event.kind == 'leave' || (event.kind == 'move' && event.x < 0 && event.y < 0)
      clear_hover
      return
    end
    index = button_at(event.x, event.y)
    case event.kind
    when 'move' then update_hot(index)
    when 'down' then choose(index) if index >= 0
    end
  end

  def move_focus(delta)
    @focus = (@focus + delta) % button_count
    @app.invalidate
  end

  def update_hot(index)
    return if @hot == index

    @hot = index
    @app.invalidate
  end

  def clear_hover
    update_hot(-1)
  end

  def choose(index)
    return if index < 0 || index >= button_count || @pending_mode

    @focus = index
    @hot = -1
    @pending_mode = index == 0 ? MODE_ONE : MODE_TWO
    @fade_out_started_at = now_ticks
    @app.invalidate
  end

  def button_at(x, y)
    index = 0
    while index < button_count
      return index if UI.inside?(button_rect(index), x, y)

      index += 1
    end
    -1
  end

  # ---- geometry ----

  def compact? = @app.width < 340 || @app.height < 240
  def margin = compact? ? 6 : 16
  def title_h = compact? ? 16 : 30
  def subtitle_h = compact? ? 0 : 20
  def show_subtitle? = !compact? && !@subtitle.empty?

  def gem_size
    return 24 if compact?

    @app.height < 400 ? 64 : 128
  end

  def gem_gap = compact? ? 4 : 8

  def button_h
    return 42 unless compact?

    @app.height < 140 ? 20 : 24
  end

  def button_gap = compact? ? 6 : 12

  def hint_h
    return 0 if @app.height < 110

    compact? ? 12 : 20
  end

  def button_w
    room = @app.width - (2 * margin)
    w = room > 360 ? 360 : room
    w < 20 ? 20 : w
  end

  def block_h
    buttons_h = (button_count * button_h) + ((button_count - 1) * button_gap)
    gem_size + gem_gap + title_h + (show_subtitle? ? subtitle_h : 0) + button_gap + buttons_h +
      button_gap + hint_h
  end

  def block_top = [(@app.height - block_h) / 2, margin].max
  def title_y = block_top + gem_size + gem_gap
  def subtitle_y = title_y + title_h

  def buttons_top
    title_y + title_h + (show_subtitle? ? subtitle_h : 0) + button_gap
  end

  def button_rect(index)
    [(@app.width - button_w) / 2, buttons_top + (index * (button_h + button_gap)),
     button_w, button_h]
  end

  def hint_y
    buttons_h = (button_count * button_h) + ((button_count - 1) * button_gap)
    buttons_top + buttons_h + (compact? ? 2 : 8)
  end

  # ---- drawing ----

  def draw(canvas)
    now = now_ticks
    canvas.clear(Theme::WINDOW)
    canvas.fill(0, 0, @app.width, 2, Theme::BLUE)
    draw_gem(canvas, now)
    draw_title(canvas, now)
    draw_buttons(canvas, now)
    draw_hint(canvas, now) if hint_h > 0
    draw_fade_out(canvas, now) if @pending_mode
  end

  def draw_gem(canvas, now)
    size = gem_size
    x = (@app.width - size) / 2
    @gem.draw(canvas, x, block_top, size, now)
  end

  def draw_title(canvas, now)
    font = compact? ? Gfx::BOLD : Gfx::TITLE
    title = fit_text(canvas, @app.title.to_s, @app.width - (2 * margin), font)
    tw = canvas.text_w(title, font)
    canvas.text((@app.width - tw) / 2, title_y, title, Theme::TEXT, font)
    if show_subtitle?
      sub = fit_text(canvas, @subtitle, @app.width - (2 * margin), Gfx::SMALL)
      sw = canvas.text_w(sub, Gfx::SMALL)
      canvas.text((@app.width - sw) / 2, subtitle_y, sub, Theme::DIM, Gfx::SMALL)
    end
    height = title_h + (show_subtitle? ? subtitle_h : 0)
    @intro.cover(canvas, 0, title_y, @app.width, height,
                 @intro.progress(now, 0, TITLE_FADE), Theme::WINDOW)
  end

  def draw_buttons(canvas, now)
    labels = button_labels
    index = 0
    while index < button_count
      x, y, w, h = button_rect(index)
      focused = @focus == index
      hot = @hot == index
      fill = hot ? Theme::FIELD : Theme::PANEL
      canvas.rrect(x, y, w, h, compact? ? 7 : 10, fill)
      border = if focused
                 Theme::BLUE
               elsif hot
                 Theme::TEXT
               else
                 Theme::BORDER
               end
      canvas.rrect_line(x, y, w, h, compact? ? 7 : 10, border)
      UI.focus_ring(canvas, x, y, w, h, compact? ? 7 : 10) if focused
      font = compact? ? Gfx::SMALL : Gfx::BOLD
      label = fit_text(canvas, labels[index], w - 16, font)
      canvas.text_center(x, y, w, h, label, Theme::TEXT, font)
      progress = @intro.progress(now, BUTTON_DELAY + (index * BUTTON_STAGGER), BUTTON_FADE)
      @intro.cover(canvas, x - 3, y - 3, w + 6, h + 6, progress, Theme::WINDOW)
      index += 1
    end
  end

  def draw_fade_out(canvas, now)
    elapsed = (now - @fade_out_started_at).clamp(0, FADE_OUT_TICKS)
    raw = (elapsed * 256) / FADE_OUT_TICKS
    @intro.veil(canvas, 0, 0, @app.width, @app.height, raw, Theme::WINDOW)
  end

  def button_labels
    return SINGLE_LABELS if button_count == 1
    return SHORT_LABELS if button_count == 2 && compact?

    button_count == 2 ? LABELS : SHORT_LABELS
  end

  def draw_hint(canvas, now)
    hint = if button_count == 1
             compact? ? 'Enter starts  •  1' : 'Press Enter, Space, or click Start'
           elsif compact?
             '← → choose  •  Enter starts  •  1 / 2'
           else
             '← → choose a mode  •  Enter or Space starts  •  1 / 2'
           end
    text = fit_text(canvas, hint, @app.width - (2 * margin), Gfx::SMALL)
    tw = canvas.text_w(text, Gfx::SMALL)
    canvas.text((@app.width - tw) / 2, hint_y, text, Theme::DIM, Gfx::SMALL)
    delay = BUTTON_DELAY + (button_count * BUTTON_STAGGER)
    @intro.cover(canvas, 0, hint_y - 2, @app.width, compact? ? 14 : 18,
                 @intro.progress(now, delay, HINT_FADE), Theme::WINDOW)
  end

  def now_ticks
    defined?(Port) ? Port.ticks : 0
  end

  def fit_text(canvas, text, room, font)
    return text if room <= 0 || canvas.text_w(text, font) <= room

    cut = text.length
    cut -= 1 while cut > 1 && canvas.text_w("#{text[0, cut]}...", font) > room
    cut <= 1 ? text[0, 1].to_s : "#{text[0, cut]}..."
  end
end

# Shared input routing for a game app whose window opens on a StartScreen.
module StartScreenHost
  def start_open? = @start.open?

  def start_key?(event)
    return false unless @start.open?

    @start.key(event)
    true
  end

  def start_mouse?(event)
    return false unless @start.open?

    @start.mouse(event)
    true
  end

  def start_draw?(canvas)
    return false unless @start.open?

    @start.draw(canvas)
    true
  end

  def start_tick?
    return false unless @start.open?

    @start.tick
    true
  end

  def begin_screen_fade_in(now)
    @screen_fade_started_at = now
  end

  def screen_fade_active?
    !@screen_fade_started_at.nil?
  end

  def screen_fade_update
    return unless screen_fade_active?

    now = defined?(Port) ? Port.ticks : 0
    @screen_fade_started_at = nil if now - @screen_fade_started_at >= StartScreen::SCREEN_FADE_IN_TICKS
    invalidate
  end

  def draw_screen_fade_in(canvas)
    return unless screen_fade_active?

    now = defined?(Port) ? Port.ticks : 0
    elapsed = (now - @screen_fade_started_at).clamp(0, StartScreen::SCREEN_FADE_IN_TICKS)
    raw = (elapsed * 256) / StartScreen::SCREEN_FADE_IN_TICKS
    progress = (raw * raw * (768 - (2 * raw))) / 65_536
    alpha = 255 - ((progress * 255) / 256)
    return if alpha <= 0

    canvas.fill(0, 0, width, height, (alpha << 24) | (Theme::WINDOW & 0xFFFFFF))
  end
end
