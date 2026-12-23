# A window on the desktop: an app, the canvas it draws its client area on,
# and where the frame is. The window manager (lib/wm.rb) draws the frame.
class Window
  TITLE_H = 34
  RADIUS = 10
  MIN_W = 200
  MIN_H = 120
  GRIP = 14 # the resize corner at the bottom right

  attr_accessor :x, :y, :dirty, :minimized, :shown_title, :compact_maximized
  attr_reader :app, :canvas, :w, :h

  def initialize(app, x, y, width, height)
    @app = app
    @x = x
    @y = y
    @w = width
    @h = height + TITLE_H
    @canvas = Canvas.new(width, height, Theme::WINDOW)
    @dirty = true
    @minimized = false
    @docked = false
    @maximized = false
    @compact_maximized = false
    @shown_title = app.title
    # where to go back to from a maximized or snapped place: x, y, client width and height
    @free_x = x
    @free_y = y
    @free_w = width
    @free_h = height
  end

  # the client area's size
  def cw = @w
  def ch = @h - TITLE_H
  def maximized? = @maximized

  # maximized or snapped to an edge of the screen
  def docked? = @docked

  def contains?(px, py) = px >= @x && py >= @y && px < @x + @w && py < @y + @h
  def in_title?(px, py) = contains?(px, py) && py < @y + TITLE_H
  def in_client?(px, py) = contains?(px, py) && py >= @y + TITLE_H
  def in_grip?(px, py) = px >= @x + @w - GRIP && py >= @y + @h - GRIP && contains?(px, py)

  # the frame: title bar and client area
  def frame = Rect.new(@x, @y, @x + @w, @y + @h)

  # everything that changes when the window moves: the frame and its shadow
  def bounds = Rect.new(@x - 24, @y - 18, @x + @w + 24, @y + @h + 30)

  # The part that hides everything behind it: all but the first and last
  # RADIUS rows, where the round corners show what is behind.
  def opaque = Rect.new(@x, @y + RADIUS, @x + @w, @y + @h - RADIUS)

  # the traffic lights: 0 close, 1 minimize, 2 maximize, -1 none
  def light_at(px, py)
    3.times do |i|
      cx = @x + 20 + (i * 20)
      cy = @y + (TITLE_H / 2)
      return i if ((px - cx) * (px - cx)) + ((py - cy) * (py - cy)) <= 64
    end
    -1
  end

  # a new client size; the app is told and draws again
  def resize(width, height)
    width = width.clamp(MIN_W, 1600)
    height = height.clamp(MIN_H, 1000)
    return if width == cw && height == ch

    @w = width
    @h = height + TITLE_H
    @canvas = Canvas.new(width, height, Theme::WINDOW)
    @dirty = true
    @app.resized(width, height)
  end

  # Fills the rectangle (frame included) and remembers where it was, for undock
  def dock(left, top, width, height)
    remember_free_place unless @docked
    @docked = true
    @maximized = false
    @x = left
    @y = top
    resize(width, height - TITLE_H)
  end

  # back to the size from before dock, and to the place
  def undock
    return unless @docked

    detach
    @x = @free_x
    @y = @free_y
    resize(@free_w, @free_h)
  end

  # no longer docked, but stays where it is: the user resizes it by hand
  def detach
    @docked = false
    @maximized = false
  end

  def toggle_maximize(screen_w, screen_h)
    if @maximized
      undock
    else
      dock(0, 0, screen_w, screen_h - WM::TASKBAR_H)
      @maximized = true
    end
  end

  private

  def remember_free_place
    @free_x = @x
    @free_y = @y
    @free_w = cw
    @free_h = ch
  end
end
