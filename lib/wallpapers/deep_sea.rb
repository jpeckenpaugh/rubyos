# Deep Sea: turquoise water that darkens with depth, rays of light fanning
# out from above the surface, a dim seabed and a few bubbles.
class DeepSeaWallpaper < WallpaperDesign
  LIGHT_ACROSS = 0.36 # where the light comes from: above the picture
  LIGHT_ABOVE = 0.35
  SEABED = 0.86

  def name = 'Deep Sea'
  def divisor = 4

  def initialize
    super
    @width = 1
    @height = 1
  end

  def prepare(width, height)
    @width = width
    @height = height
  end

  def paint_row(canvas, row)
    pixels = canvas.px
    down = row.to_f / @height
    index = row * @width
    col = 0
    while col < @width
      pixels[index + col] = water_color(col.to_f / @width, down)
      col += 1
    end
  end

  # across and down run from 0.0 to 1.0 over the picture
  # @rbs (Float, Float) -> Integer
  def water_color(across, down)
    light = rays(across, down)
    dusk = seabed_shade(across, down)
    red = (22 - (20 * down) + (light * 70)) * dusk
    green = (150 - (140 * down * (1.6 - (0.6 * down))) + (light * 120)) * dusk
    blue = (176 - (132 * down) + (light * 90)) * dusk
    Gfx.rgb(red.to_i.clamp(0, 255), green.to_i.clamp(0, 255), blue.to_i.clamp(0, 255))
  end

  # Brightness of the rays: every ray is a line through the light, so the
  # pattern depends only on the direction from the light to the point.
  def rays(across, down)
    direction = (across - LIGHT_ACROSS) / (down + LIGHT_ABOVE)
    wave = Math.sin(direction * 9.0) + (0.6 * Math.sin((direction * 23.0) + 1.7)) +
           (0.3 * Math.sin((direction * 41.0) + 0.5))
    return 0.0 if wave <= 0.0

    wave * wave * 0.28 * Math.exp(-down * 2.1)
  end

  # 1.0 in open water, darker in the dunes of the seabed
  def seabed_shade(across, down)
    surface = SEABED + (0.035 * Math.sin((across * 5.0) + 1.0)) + (0.015 * Math.sin(across * 13.0))
    return 1.0 if down < surface

    [1.0 - ((down - surface) * 9.0), 0.35].max
  end

  def paint_details(canvas)
    dice = Dice.new(7_301)
    unit = [canvas.h / 180, 1].max
    (canvas.w / 28).times do
      x = dice.roll(canvas.w)
      y = dice.between(canvas.h / 5, canvas.h * 9 / 10)
      radius = dice.between(unit, unit * 3)
      canvas.circle(x, y, radius, 0x1CFFFFFF)
      canvas.circle(x - (radius / 3), y - (radius / 3), [radius / 3, 1].max, 0x38FFFFFF)
    end
  end
end
