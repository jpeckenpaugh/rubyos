# Raster, continued: text. A glyph is a block of coverage values (0..255)
# in the font's bitmap; drawing it blends the text color through them.
class Raster
  # text with its top at y; answers the x after it
  # @rbs (Integer, Integer, String, Integer, Integer) -> Integer
  def text(x, y, str, color, font)
    face = Gfx.font(font)
    metrics = face.metrics
    bitmap = face.bitmap
    str.each_codepoint do |codepoint|
      break if x >= @clip_x1

      glyph = Gfx.glyph(codepoint) * 6
      draw_glyph(metrics, bitmap, glyph, x + metrics[glyph + 1], y + metrics[glyph + 2], color)
      x += metrics[glyph]
    end
    x
  end

  # text centered in the box (x, y, w, h)
  # @rbs (Integer, Integer, Integer, Integer, String, Integer, Integer) -> Integer
  def text_center(x, y, w, h, str, color, font)
    left = x + ((w - Gfx.text_width(str, font)) / 2)
    text(left, y + ((h - Gfx.font(font).line_height) / 2), str, color, font)
  end

  # the glyph whose six metrics start at index glyph, its top left at (left, top)
  # @rbs (Array[Integer], Array[Integer], Integer, Integer, Integer, Integer) -> void
  def draw_glyph(metrics, bitmap, glyph, left, top, color)
    width = metrics[glyph + 3]
    height = metrics[glyph + 4]
    first_col = @clip_x0 > left ? @clip_x0 - left : 0
    last_col = @clip_x1 - left < width ? @clip_x1 - left : width
    row = @clip_y0 > top ? @clip_y0 - top : 0
    last_row = @clip_y1 - top < height ? @clip_y1 - top : height
    alpha = (color >> 24) & 0xFF
    pixels = @px
    while row < last_row
      source = metrics[glyph + 5] + (row * width)
      dest = ((top + row) * @w) + left
      col = first_col
      while col < last_col
        coverage = bitmap[source + col]
        pixels[dest + col] = Gfx.over(pixels[dest + col], color, alpha * coverage / 255) if coverage > 0
        col += 1
      end
      row += 1
    end
  end
end
