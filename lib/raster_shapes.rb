# Raster, continued: rounded rectangles, shadows, lines and triangles.
class Raster
  # a filled rounded rectangle, anti-aliased
  # @rbs (Integer, Integer, Integer, Integer, Integer, Integer) -> void
  def rrect(x, y, w, h, radius, color)
    radius = [radius, w / 2, h / 2].min
    if radius <= 0
      fill(x, y, w, h, color)
    else
      fill(x, y + radius, w, h - (2 * radius), color)
      fill(x + radius, y, w - (2 * radius), radius, color)
      fill(x + radius, y + h - radius, w - (2 * radius), radius, color)
      corners(x, y, w, h, radius, Masks.corner(radius), color)
    end
  end

  # a 1-pixel rounded outline
  # @rbs (Integer, Integer, Integer, Integer, Integer, Integer) -> void
  def rrect_line(x, y, w, h, radius, color)
    fill(x + radius, y, w - (2 * radius), 1, color)
    fill(x + radius, y + h - 1, w - (2 * radius), 1, color)
    fill(x, y + radius, 1, h - (2 * radius), color)
    fill(x + w - 1, y + radius, 1, h - (2 * radius), color)
    corners(x, y, w, h, radius, Masks.ring(radius), color) if radius > 0
  end

  # the four size x size corner squares of the rectangle, painted through
  # the mask of the top left one
  # @rbs (Integer, Integer, Integer, Integer, Integer, Array[Integer], Integer) -> void
  def corners(x, y, w, h, size, mask, color)
    right = x + w - size
    bottom = y + h - size
    corner(x, y, size, mask, false, false, color)
    corner(right, y, size, mask, true, false, color)
    corner(x, bottom, size, mask, false, true, color)
    corner(right, bottom, size, mask, true, true, color)
  end

  # The size x size square at (left, top) painted with color where the mask
  # (a coverage 0..255 per pixel) says so; mirrored for the other corners.
  # @rbs (Integer, Integer, Integer, Array[Integer], bool, bool, Integer) -> void
  def corner(left, top, size, mask, mirror_x, mirror_y, color)
    alpha = (color >> 24) & 0xFF
    pixels = @px
    first_col = @clip_x0 > left ? @clip_x0 - left : 0
    last_col = @clip_x1 - left < size ? @clip_x1 - left : size
    row = @clip_y0 > top ? @clip_y0 - top : 0
    last_row = @clip_y1 - top < size ? @clip_y1 - top : size
    while row < last_row
      mask_row = (mirror_y ? size - 1 - row : row) * size
      dest = ((top + row) * @w) + left
      col = first_col
      while col < last_col
        coverage = mask[mask_row + (mirror_x ? size - 1 - col : col)]
        pixels[dest + col] = Gfx.over(pixels[dest + col], color, alpha * coverage / 255) if coverage > 0
        col += 1
      end
      row += 1
    end
  end

  # a soft shadow of the given size around the rounded rectangle, not under it
  # @rbs (Integer, Integer, Integer, Integer, Integer, Integer, Integer) -> void
  def shadow(x, y, w, h, radius, size, alpha)
    radius = [radius, w / 2, h / 2].min
    corners(x - size, y - size, w + (2 * size), h + (2 * size), radius + size,
            Masks.shadow_corner(radius, size, alpha), 0xFF000000)
    darkness = Masks.shadow_edge(size, alpha)
    distance = 0
    while distance < size
      fill(x + radius, y - 1 - distance, w - (2 * radius), 1, darkness[distance] << 24)
      fill(x + radius, y + h + distance, w - (2 * radius), 1, darkness[distance] << 24)
      distance += 1
    end
    darken_columns(x - size, y + radius, h - (2 * radius), darkness, true)
    darken_columns(x + w, y + radius, h - (2 * radius), darkness, false)
  end

  # A shadow beside a straight vertical edge: height rows from (left, top),
  # as wide as the darkness table, which runs away from the edge. mirrored:
  # the edge is on the right.
  # @rbs (Integer, Integer, Integer, Array[Integer], bool) -> void
  def darken_columns(left, top, height, darkness, mirrored)
    size = darkness.size
    first_col = @clip_x0 > left ? @clip_x0 - left : 0
    last_col = @clip_x1 - left < size ? @clip_x1 - left : size
    row = @clip_y0 > top ? @clip_y0 : top
    last_row = @clip_y1 < top + height ? @clip_y1 : top + height
    pixels = @px
    while row < last_row
      dest = (row * @w) + left
      col = first_col
      while col < last_col
        pixels[dest + col] = Gfx.over(pixels[dest + col], 0xFF000000, darkness[mirrored ? size - 1 - col : col])
        col += 1
      end
      row += 1
    end
  end

  # an anti-aliased line (Xiaolin Wu)
  # @rbs (Integer, Integer, Integer, Integer, Integer) -> void
  def line(x0, y0, x1, y1, color)
    steep = (y1 - y0).abs > (x1 - x0).abs
    x0, y0, x1, y1 = y0, x0, y1, x1 if steep
    x0, y0, x1, y1 = x1, y1, x0, y0 if x0 > x1
    # y in 1/65536 pixels, so that the loop needs no Float
    slope = x1 == x0 ? 0 : ((y1 - y0) << 16) / (x1 - x0)
    y = y0 << 16
    x = x0
    while x <= x1
      whole = y >> 16
      part = (y & 0xFFFF) >> 8
      plot_steep(steep, x, whole, color, 255 - part)
      plot_steep(steep, x, whole + 1, color, part)
      y += slope
      x += 1
    end
  end

  # @rbs (bool, Integer, Integer, Integer, Integer) -> void
  def plot_steep(steep, x, y, color, coverage)
    steep ? plot(y, x, color, coverage) : plot(x, y, color, coverage)
  end

  # a filled triangle: the pixels whose centers are inside
  # @rbs (Integer, Integer, Integer, Integer, Integer, Integer, Integer) -> void
  def tri(x0, y0, x1, y1, x2, y2, color)
    area = ((x1 - x0) * (y2 - y0)) - ((x2 - x0) * (y1 - y0))
    return if area == 0

    x1, y1, x2, y2 = x2, y2, x1, y1 if area < 0 # so that inside is on the same side of all three edges
    row = [[y0, y1, y2].min, @clip_y0].max
    last_row = [[y0, y1, y2].max, @clip_y1 - 1].min
    first_col = [[x0, x1, x2].min, @clip_x0].max
    last_col = [[x0, x1, x2].max, @clip_x1 - 1].min
    while row <= last_row
      tri_row(row, first_col, last_col, [x0, y0, x1, y1, x2, y2], color)
      row += 1
    end
  end

  # One row of a triangle. The three edge functions are evaluated at the
  # first pixel's center (in half pixels, to stay in Integers) and then
  # stepped: each changes by a constant from one column to the next.
  # @rbs (Integer, Integer, Integer, Array[Integer], Integer) -> void
  def tri_row(row, first_col, last_col, corners, color)
    x0, y0, x1, y1, x2, y2 = corners
    center_x = (2 * first_col) + 1
    center_y = (2 * row) + 1
    edge0 = Raster.edge(x0, y0, x1, y1, center_x, center_y)
    edge1 = Raster.edge(x1, y1, x2, y2, center_x, center_y)
    edge2 = Raster.edge(x2, y2, x0, y0, center_x, center_y)
    alpha = (color >> 24) & 0xFF
    pixels = @px
    i = (row * @w) + first_col
    stop = (row * @w) + last_col
    while i <= stop
      pixels[i] = Gfx.over(pixels[i], color, alpha) if edge0 >= 0 && edge1 >= 0 && edge2 >= 0
      edge0 -= 2 * (y1 - y0)
      edge1 -= 2 * (y2 - y1)
      edge2 -= 2 * (y0 - y2)
      i += 1
    end
  end

  # Which side of the edge from (from_x, from_y) to (to_x, to_y) the point is on (>= 0:
  # inside, for a triangle of positive area); the point is in half pixels.
  # @rbs (Integer, Integer, Integer, Integer, Integer, Integer) -> Integer
  def self.edge(from_x, from_y, to_x, to_y, point_x, point_y)
    ((to_x - from_x) * (point_y - (2 * from_y))) - ((to_y - from_y) * (point_x - (2 * from_x)))
  end
end
