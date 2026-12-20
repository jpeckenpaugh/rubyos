# Drawing, all in Ruby. Colors are 0xAARRGGBB Integers: alpha 0xFF is opaque,
# less blends.
#
# Two layers, because Spinel infers types for the whole program at once: one
# app that passes a Float or a value out of a mixed Array to a drawing call
# would turn that parameter, and soon every pixel, into a boxed value.
#   Raster (lib/raster.rb) does the pixel work and only ever sees Integers.
#   Canvas, below, is what apps and the window manager call: it takes any
#   number, converts it and hands it on.
require_relative 'font'
require_relative 'masks'
require_relative 'raster'
require_relative 'raster_shapes'
require_relative 'raster_text'
require_relative 'raster_images'

module Gfx
  # the fonts of lib/font_data.rb: DejaVu Sans, Sans Bold, Sans Mono, small, title, huge
  UI = 0
  BOLD = 1
  MONO = 2
  SMALL = 3
  TITLE = 4
  HUGE = 5
  CLOCK_TIME = 6
  CLOCK_DATE = 7
  MOBILE_FONT_PERCENT = 75
  MOBILE_CLOCK_PERCENT = 50
  @mobile = false
  @scaled_fonts = {}

  def self.rgb(red, green, blue, alpha = 255)
    (alpha.to_i << 24) | (red.to_i << 16) | (green.to_i << 8) | blue.to_i
  end

  # color with its alpha replaced
  def self.alpha(color, alpha) = (color.to_i & 0xFFFFFF) | (alpha.to_i << 24)

  # color over dest with the coverage alpha (0..255); the result is opaque
  def self.blend(dest, color, alpha) = over(dest.to_i, color.to_i, alpha.to_i)

  # blend for Integers only: the form the pixel loops call
  # @rbs (Integer, Integer, Integer) -> Integer
  def self.over(dest, color, alpha)
    return color | 0xFF000000 if alpha >= 255
    return dest if alpha <= 0

    keep = 255 - alpha
    red_blue = ((((color & 0xFF00FF) * alpha) + ((dest & 0xFF00FF) * keep) + 0x800080) >> 8) & 0xFF00FF
    green = ((((color & 0xFF00) * alpha) + ((dest & 0xFF00) * keep) + 0x8000) >> 8) & 0xFF00
    0xFF000000 | red_blue | green
  end

  # the color amount (0.0..1.0) of the way from one color to another, alpha too
  def self.mix(from, to, amount) = mix256(from.to_i, to.to_i, (amount.to_f * 256).round.clamp(0, 256))

  # from mixed with to by weight/256 (0..256), all four channels, in integers
  # @rbs (Integer, Integer, Integer) -> Integer
  def self.mix256(from, to, weight)
    keep = 256 - weight
    red_blue = ((((from & 0xFF00FF) * keep) + ((to & 0xFF00FF) * weight)) >> 8) & 0xFF00FF
    alpha_green = ((((from >> 8) & 0xFF00FF) * keep) + (((to >> 8) & 0xFF00FF) * weight)) & 0xFF00FF00
    red_blue | alpha_green
  end

  # from mixed with to by weight/256 (0..256), red, green and blue only
  def self.lerp(from, to, weight) = mix256(from.to_i & 0xFFFFFF, to.to_i & 0xFFFFFF, weight.to_i)

  # the point of the rounded rectangle's inner rectangle nearest to (px, py):
  # the center of the corner circle when the point is in a corner
  def self.nearest_inner(px, py, rect_x, rect_y, rect_w, rect_h, radius)
    [px.clamp(rect_x + radius, rect_x + rect_w - radius), py.clamp(rect_y + radius, rect_y + rect_h - radius)]
  end

  # How much (0..255) of the pixel centered at (px, py) the rounded rectangle
  # covers. For apps; the Raster uses the tables of lib/masks.rb instead.
  def self.coverage(px, py, rect_x, rect_y, rect_w, rect_h, radius)
    edge = [px - rect_x, rect_x + rect_w - px, py - rect_y, rect_y + rect_h - py].min
    return 0 if edge <= -0.5

    if radius > 0
      nx, ny = nearest_inner(px, py, rect_x, rect_y, rect_w, rect_h, radius)
      if nx != px && ny != py
        outside = Math.sqrt(((px - nx) * (px - nx)) + ((py - ny) * (py - ny))) - radius
        return 0 if outside >= 0.5
        return ((0.5 - outside) * 255).to_i if outside > -0.5
      end
    end
    edge >= 0.5 ? 255 : ((edge + 0.5) * 255).to_i
  end
end

# The colors of the desktop. Apps use these so that they look alike.
module Theme
  WINDOW     = 0xFF1C1D26 # a window's background
  PANEL      = 0xFF252733 # a raised area in a window
  FIELD      = 0xFF14151C # a text field
  BORDER     = 0xFF343747
  TEXT       = 0xFFE8E9F0
  DIM        = 0xFF9095A8 # secondary text
  FAINT      = 0xFF5A5F73
  ACCENT     = 0xFFE5245E # Ruby red
  ACCENT2    = 0xFF7C5CFF # violet
  BLUE       = 0xFF4C9AFF
  GREEN      = 0xFF3DD68C
  YELLOW     = 0xFFFFC145
  ORANGE     = 0xFFFF8A3D
  SELECTION  = 0x664C9AFF
  TITLE_ON   = 0xFF2A2C39
  TITLE_OFF  = 0xFF20212B

  # The accent the user chose in Settings. ACCENT stays the default; code
  # that should follow the choice asks Theme.accent.
  @accent = ACCENT

  def self.accent = @accent

  def self.accent=(color)
    @accent = color | 0xFF000000
  end

  # the accent mixed with white, for highlights on top of it
  def self.accent_light = Gfx.mix256(@accent, 0xFFFFFFFF, 77)
end

# A surface: an image in memory to draw on. A window's client area is one,
# and so is the screen's back buffer. Every call clips to the clip rectangle
# (all of the surface unless clip says otherwise).
class Canvas
  attr_reader :raster

  # @rbs @raster: Raster

  def initialize(width, height, color = 0)
    @raster = Raster.new(width.to_i, height.to_i, color.to_i)
  end

  def w = @raster.w
  def h = @raster.h

  # the pixels, row by row: px[(y * w) + x]
  def px = @raster.px

  def clip(x, y, w, h) = @raster.clip(x.to_i, y.to_i, w.to_i, h.to_i)
  def noclip = @raster.noclip
  def inside_clip?(x, y) = @raster.inside_clip?(x.to_i, y.to_i)
  def get(x, y) = @raster.get(x.to_i, y.to_i)

  # one pixel; coverage (0..255) scales the color's own alpha
  def plot(x, y, color, coverage = 255) = @raster.plot(x.to_i, y.to_i, color.to_i, coverage.to_i)
  def pixel(x, y, color) = @raster.plot(x.to_i, y.to_i, color.to_i, 255)

  def clear(color) = @raster.clear(color.to_i)
  def fill(x, y, w, h, color) = @raster.fill(x.to_i, y.to_i, w.to_i, h.to_i, color.to_i)

  # a gradient from the color from (top, or left) to the color to
  def grad(x, y, w, h, from, to, horizontal: false)
    @raster.grad(x.to_i, y.to_i, w.to_i, h.to_i, from.to_i, to.to_i, horizontal ? true : false)
  end

  # a filled rounded rectangle, anti-aliased
  def rrect(x, y, w, h, radius, color) = @raster.rrect(x.to_i, y.to_i, w.to_i, h.to_i, radius.to_i, color.to_i)

  # a 1-pixel rounded outline
  def rrect_line(x, y, w, h, radius, color)
    @raster.rrect_line(x.to_i, y.to_i, w.to_i, h.to_i, radius.to_i, color.to_i)
  end

  def circle(cx, cy, radius, color)
    r = radius.to_i
    @raster.rrect(cx.to_i - r, cy.to_i - r, 2 * r, 2 * r, r, color.to_i)
  end

  # a soft shadow of the given size around the rounded rectangle, not under it
  def shadow(x, y, w, h, radius, size, alpha)
    @raster.shadow(x.to_i, y.to_i, w.to_i, h.to_i, radius.to_i, size.to_i, alpha.to_i)
  end

  # an anti-aliased line
  def line(x0, y0, x1, y1, color) = @raster.line(x0.to_i, y0.to_i, x1.to_i, y1.to_i, color.to_i)

  # a filled triangle
  def tri(x0, y0, x1, y1, x2, y2, color)
    @raster.tri(x0.to_i, y0.to_i, x1.to_i, y1.to_i, x2.to_i, y2.to_i, color.to_i)
  end

  # text with its top at y; answers the x after it. UTF-8 is fine.
  def text(x, y, str, color, font = Gfx::UI) = @raster.text(x.to_i, y.to_i, str.to_s, color.to_i, font.to_i)
  def text_w(str, font = Gfx::UI) = Gfx.text_width(str.to_s, font.to_i)
  def font_h(font = Gfx::UI) = Gfx.font(font.to_i).line_height

  # text centered in the box (x, y, w, h)
  def text_center(x, y, w, h, str, color, font = Gfx::UI)
    @raster.text_center(x.to_i, y.to_i, w.to_i, h.to_i, str.to_s, color.to_i, font.to_i)
  end

  # a rounded button, lighter when hot
  def button(x, y, w, h, label, hot: false, primary: false)
    base = primary ? Theme.accent : Theme::PANEL
    rrect(x, y, w, h, 7, hot ? Gfx.mix256(base, 0xFFFFFFFF, 31) : base)
    text_center(x, y, w, h, label, Theme::TEXT, Gfx::UI)
  end

  # all of src at (x, y)
  # @rbs (Canvas, untyped, untyped) -> void
  def draw(src, x, y)
    from = src.raster
    @raster.blit(from, x.to_i, y.to_i, 0, 0, from.w, from.h, 255, false)
  end

  # the rectangle (x, y, w, h) of src, an image the size of this one, to the same place
  # @rbs (Canvas, untyped, untyped, untyped, untyped) -> void
  def copy_area(src, x, y, w, h)
    @raster.blit(src.raster, x.to_i, y.to_i, x.to_i, y.to_i, w.to_i, h.to_i, 255, false)
  end

  # the same with the rectangle's corners cut round, anti-aliased
  # @rbs (Canvas, untyped, untyped, untyped, untyped, untyped) -> void
  def copy_area_round(src, x, y, w, h, radius)
    @raster.copy_round(src.raster, x.to_i, y.to_i, w.to_i, h.to_i, radius.to_i)
  end

  # all of src at (x, y), blended by the alpha of each source pixel
  # @rbs (Canvas, untyped, untyped) -> void
  def draw_alpha(src, x, y)
    from = src.raster
    @raster.blit(from, x.to_i, y.to_i, 0, 0, from.w, from.h, 255, true)
  end

  # The part (sx, sy, w, h) of src at (dx, dy). alpha fades all of it;
  # per_pixel blends by each source pixel's own alpha instead of copying.
  def blit(src, dx, dy, sx: 0, sy: 0, w: src.w, h: src.h, alpha: 255, per_pixel: false)
    blit_part(src, dx.to_i, dy.to_i, sx.to_i, sy.to_i, w.to_i, h.to_i, alpha.to_i, per_pixel ? true : false)
  end

  # @rbs (Canvas, Integer, Integer, Integer, Integer, Integer, Integer, Integer, bool) -> void
  def blit_part(src, dx, dy, sx, sy, w, h, alpha, per_pixel)
    @raster.blit(src.raster, dx, dy, sx, sy, w, h, alpha, per_pixel)
  end

  # All of src at (dx, dy) with its corners cut to radius, anti-aliased:
  # which = 1 the top corners, 2 the bottom ones, 3 all four.
  # @rbs (Canvas, untyped, untyped, untyped, untyped) -> void
  def blit_round(src, dx, dy, radius, which)
    @raster.blit_round(src.raster, dx.to_i, dy.to_i, radius.to_i, which.to_i)
  end

  # src stretched (or shrunk) to width x height at (dx, dy), smoothed; the result is opaque
  # @rbs (Canvas, untyped, untyped, untyped, untyped) -> void
  def scale(src, dx, dy, width, height)
    @raster.scale(src.raster, dx.to_i, dy.to_i, width.to_i, height.to_i)
  end

  # a box blur of the whole surface; three passes look Gaussian
  def blur(radius) = @raster.blur(radius.to_i)
end

# The screen's video memory. Display.mode sets the Bochs/QEMU display adapter
# (BGA) to a linear framebuffer; lib/screen.rb decides between that and the
# framebuffer the firmware set up. The address handed to present is that of
# the desktop's top left pixel; a row of the screen is pitch bytes on, which
# may be more than the desktop's width (a wider mode, or padding).
module Display
  @pitch = 1280 * 4
  @swap_red_blue = false

  def self.mode(width, height)
    [[4, 0], [1, width], [2, height], [3, 32], [4, 0x41]].each do |register, value| # 0x41: on, linear
      HW.hw_outw(0x1CE, register)
      HW.hw_outw(0x1CF, value)
    end
  end

  # how the screen's memory is laid out: bytes per row, and whether red is in
  # the lowest byte instead of blue (some firmware framebuffers)
  def self.layout(pitch, swap_red_blue)
    @pitch = pitch.to_i
    @swap_red_blue = swap_red_blue ? true : false
  end

  def self.pitch = @pitch

  # copies the rectangle of the back buffer to the screen whose top left is at address lfb
  # @rbs (Canvas, untyped, untyped, untyped, untyped, untyped) -> void
  def self.present(back, lfb, x, y, w, h)
    back.raster.present(lfb.to_i, @pitch, @swap_red_blue, x.to_i, y.to_i, w.to_i, h.to_i)
  end

  # copies all of a small image to the screen_w x screen_h screen at lfb, its top left at (x, y)
  # @rbs (Canvas, untyped, untyped, untyped, untyped, untyped) -> void
  def self.present_at(image, lfb, screen_w, screen_h, x, y)
    image.raster.present_at(lfb.to_i, @pitch, @swap_red_blue, screen_w.to_i, screen_h.to_i, x.to_i, y.to_i)
  end
end
