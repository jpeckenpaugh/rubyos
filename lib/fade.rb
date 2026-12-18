# Small tick-based timing helper for one-shot screen intros and fades.
# Progress is 0..256 with smoothstep easing; cover fades an element in by
# painting its background over it, veil fades a whole screen out.
class IntroFade
  def initialize
    @started_at = nil
    @done = false
  end

  def start(now)
    @started_at = now
    @done = false
  end

  def ensure_started(now)
    start(now) if @started_at.nil?
  end

  # Returns true while the intro is still animating, including one final true
  # so the caller invalidates the frame that shows the completed intro.
  def tick?(now, total)
    ensure_started(now)
    return false if @done
    return true if now - @started_at < total

    @done = true
    true
  end

  def progress(now, delay, duration)
    ensure_started(now)
    elapsed = now - @started_at - delay
    return 0 if elapsed <= 0
    return 256 if elapsed >= duration

    raw = (elapsed * 256) / duration
    (raw * raw * (768 - (2 * raw))) / 65_536
  end

  # Paint the background over an element at alpha (255 - fade progress).
  def cover(canvas, x, y, w, h, progress, color)
    return if progress >= 256

    alpha = 255 - ((progress * 255) / 256)
    return if alpha <= 0

    canvas.fill(x, y, w, h, (alpha << 24) | (color & 0xFFFFFF))
  end

  # Paint the background over a whole screen at alpha matching fade-out
  # progress.
  def veil(canvas, x, y, w, h, progress, color)
    return if progress <= 0

    alpha = (progress * 255) / 256
    return if alpha <= 0

    canvas.fill(x, y, w, h, (alpha << 24) | (color & 0xFFFFFF))
  end
end
