# Raster, continued: copying, scaling and blurring images.
class Raster
  # The part (sx, sy, w, h) of src at (dx, dy). alpha fades all of it;
  # per_pixel blends by each source pixel's own alpha instead of copying.
  # @rbs (Raster, Integer, Integer, Integer, Integer, Integer, Integer, Integer, bool) -> void
  def blit(src, dx, dy, sx, sy, w, h, alpha, per_pixel)
    # cut the rectangle to the source, then to the clip
    left = [0 - sx, @clip_x0 - dx, 0].max
    top = [0 - sy, @clip_y0 - dy, 0].max
    width = [w, src.w - sx, @clip_x1 - dx].min - left
    height = [h, src.h - sy, @clip_y1 - dy].min - top
    return if width <= 0 || height <= 0

    row = 0
    while row < height
      dest = ((dy + top + row) * @w) + dx + left
      source = ((sy + top + row) * src.w) + sx + left
      if per_pixel || alpha < 255
        blend_from(src.px, source, dest, width, alpha, per_pixel)
      else
        copy_from(src.px, source, dest, width)
      end
      row += 1
    end
  end

  # count pixels of source_pixels from index source, copied to ours from dest
  # @rbs (Array[Integer], Integer, Integer, Integer) -> void
  def copy_from(source_pixels, source, dest, count)
    pixels = @px
    stop = dest + count
    while dest < stop
      pixels[dest] = source_pixels[source]
      dest += 1
      source += 1
    end
  end

  # the same, blended onto ours
  # @rbs (Array[Integer], Integer, Integer, Integer, Integer, bool) -> void
  def blend_from(source_pixels, source, dest, count, alpha, per_pixel)
    pixels = @px
    i = 0
    while i < count
      color = source_pixels[source + i]
      coverage = per_pixel ? ((color >> 24) & 0xFF) * alpha / 255 : alpha
      pixels[dest + i] = Gfx.over(pixels[dest + i], color, coverage)
      i += 1
    end
  end

  # All of src at (dx, dy) with its corners cut to radius, anti-aliased:
  # which = 1 the top corners, 2 the bottom ones, 3 all four.
  # @rbs (Raster, Integer, Integer, Integer, Integer) -> void
  def blit_round(src, dx, dy, radius, which)
    radius = [radius, src.w / 2, src.h / 2].min
    top_rows = (which & 1) != 0 && radius > 0 ? radius : 0
    bottom_rows = (which & 2) != 0 && radius > 0 ? radius : 0
    blit(src, dx, dy + top_rows, 0, top_rows, src.w, src.h - top_rows - bottom_rows, 255, false)
    round_band(src, dx, dy, 0, radius, false) if top_rows > 0
    round_band(src, dx, dy, src.h - radius, radius, true) if bottom_rows > 0
  end

  # The rectangle (x, y, w, h) of src, an image the size of this one, copied
  # to the same place with all four corners cut round.
  # @rbs (Raster, Integer, Integer, Integer, Integer, Integer) -> void
  def copy_round(src, x, y, w, h, radius)
    radius = [radius, w / 2, h / 2].min
    right = x + w - radius
    bottom = y + h - radius
    blit(src, x, y + radius, x, y + radius, w, h - (2 * radius), 255, false)
    blit(src, x + radius, y, x + radius, y, w - (2 * radius), radius, 255, false)
    blit(src, x + radius, bottom, x + radius, bottom, w - (2 * radius), radius, 255, false)
    corner_from(src, 0, 0, x, y, radius, false, false)
    corner_from(src, 0, 0, right, y, radius, true, false)
    corner_from(src, 0, 0, x, bottom, radius, false, true)
    corner_from(src, 0, 0, right, bottom, radius, true, true)
  end

  # the rows of src from first_row, radius of them, with both ends cut round
  # @rbs (Raster, Integer, Integer, Integer, Integer, bool) -> void
  def round_band(src, dx, dy, first_row, radius, bottom)
    blit(src, dx + radius, dy + first_row, radius, first_row, src.w - (2 * radius), radius, 255, false)
    corner_from(src, dx, dy, 0, first_row, radius, false, bottom)
    corner_from(src, dx, dy, src.w - radius, first_row, radius, true, bottom)
  end

  # The size x size square of src at (sx, sy), drawn where blit would put it
  # for a src at (dx, dy), but through the corner mask.
  # @rbs (Raster, Integer, Integer, Integer, Integer, Integer, bool, bool) -> void
  def corner_from(src, dx, dy, sx, sy, size, mirror_x, mirror_y)
    mask = Masks.corner(size)
    source_pixels = src.px
    row = 0
    while row < size
      mask_row = (mirror_y ? size - 1 - row : row) * size
      source = ((sy + row) * src.w) + sx
      col = 0
      while col < size
        coverage = mask[mask_row + (mirror_x ? size - 1 - col : col)]
        blend_pixel(dx + sx + col, dy + sy + row, source_pixels[source + col], coverage)
        col += 1
      end
      row += 1
    end
  end

  # color over the pixel at (x, y) with the coverage alpha, if the clip allows
  # @rbs (Integer, Integer, Integer, Integer) -> void
  def blend_pixel(x, y, color, alpha)
    return unless x >= @clip_x0 && y >= @clip_y0 && x < @clip_x1 && y < @clip_y1

    i = (y * @w) + x
    @px[i] = Gfx.over(@px[i], color, alpha)
  end

  # src stretched (or shrunk) to width x height at (dx, dy), smoothed: each
  # source row is stretched once, then neighbouring stretched rows are mixed.
  # The result is opaque.
  # @rbs (Raster, Integer, Integer, Integer, Integer) -> void
  def scale(src, dx, dy, width, height)
    first_col = [0, @clip_x0 - dx].max
    last_col = [width, @clip_x1 - dx].min
    return if first_col >= last_col

    rows = StretchedRows.new(src, width, first_col, last_col)
    row = [0, @clip_y0 - dy].max
    last_row = [height, @clip_y1 - dy].min
    while row < last_row
      position = StretchedRows.source_position(row, src.h, height)
      upper = rows.row(position >> 8)
      lower = rows.row([(position >> 8) + 1, src.h - 1].min)
      mix_rows(upper, lower, position & 255, ((dy + row) * @w) + dx, first_col, last_col)
      row += 1
    end
  end

  # @rbs (Array[Integer], Array[Integer], Integer, Integer, Integer, Integer) -> void
  def mix_rows(upper, lower, weight, row_start, first_col, last_col)
    pixels = @px
    col = first_col
    while col < last_col
      pixels[row_start + col] = Gfx.mix256(upper[col], lower[col], weight) | 0xFF000000
      col += 1
    end
  end

  # a box blur of the whole surface; three passes look Gaussian
  # @rbs (Integer) -> void
  def blur(radius)
    scratch = Array.new([@w, @h].max, 0)
    3.times do
      @h.times { |row| blur_run(row * @w, @w, 1, radius, scratch) }
      @w.times { |col| blur_run(col, @h, @w, radius, scratch) }
    end
  end

  # Blurs count pixels from start, stride apart: each becomes the mean of
  # the pixels up to radius away, by running sums of red, green and blue.
  # Alpha stays.
  # @rbs (Integer, Integer, Integer, Integer, Array[Integer]) -> void
  def blur_run(start, count, stride, radius, scratch)
    pixels = @px
    red = 0
    green = 0
    blue = 0
    k = 0
    while k < count
      color = pixels[start + (k * stride)]
      scratch[k] = color
      if k <= radius # the window of the first pixel
        red += (color >> 16) & 255
        green += (color >> 8) & 255
        blue += color & 255
      end
      k += 1
    end
    taken = [radius + 1, count].min
    k = 0
    while k < count
      i = start + (k * stride)
      pixels[i] = (pixels[i] & ~0xFFFFFF) | ((red / taken) << 16) | ((green / taken) << 8) | (blue / taken)
      if k >= radius
        leaving = scratch[k - radius]
        red -= (leaving >> 16) & 255
        green -= (leaving >> 8) & 255
        blue -= leaving & 255
        taken -= 1
      end
      if k + radius + 1 < count
        entering = scratch[k + radius + 1]
        red += (entering >> 16) & 255
        green += (entering >> 8) & 255
        blue += entering & 255
        taken += 1
      end
      k += 1
    end
  end
end

# The rows of an image stretched to a new width (columns first_col...last_col
# of it), made when asked for. The last two are kept: scaling mixes two
# neighbouring source rows for each output row and moves down steadily.
class StretchedRows
  # @rbs (Raster, Integer, Integer, Integer) -> void
  def initialize(src, width, first_col, last_col)
    @src = src
    @first_col = first_col
    @last_col = last_col
    @lefts = Array.new(width, 0)
    @weights = Array.new(width, 0)
    (first_col...last_col).each do |col|
      position = StretchedRows.source_position(col, src.w, width)
      @lefts[col] = position >> 8
      @weights[col] = position & 255
    end
    @kept = [Array.new(width, 0), Array.new(width, 0)]
    @kept_rows = [-1, -1]
    @newest = 0
  end

  # where output pixel index lands in the source, in 1/256 pixels (pixel centres line up)
  # @rbs (Integer, Integer, Integer) -> Integer
  def self.source_position(index, source_size, size)
    position = ((((2 * index) + 1) * source_size * 128) / size) - 128
    position < 0 ? 0 : position
  end

  # @rbs (Integer) -> Array[Integer]
  def row(source_row)
    if @kept_rows[@newest] != source_row
      @newest = 1 - @newest
      if @kept_rows[@newest] != source_row
        stretch(source_row, @kept[@newest])
        @kept_rows[@newest] = source_row
      end
    end
    @kept[@newest]
  end

  # @rbs (Integer, Array[Integer]) -> void
  def stretch(source_row, out)
    pixels = @src.px
    start = source_row * @src.w
    last = start + @src.w - 1
    col = @first_col
    while col < @last_col
      left = start + @lefts[col]
      right = left < last ? left + 1 : last
      out[col] = Gfx.mix256(pixels[left], pixels[right], @weights[col])
      col += 1
    end
  end
end
