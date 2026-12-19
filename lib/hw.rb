# The hardware, as Ruby sees it: C functions in kernel.c (ffi_func), and the
# small drivers written on top of them.
module HW
  ffi_func :hw_outb,   %i[long long], :void
  ffi_func :hw_inb,    [:long], :long
  ffi_func :hw_outw,   %i[long long], :void
  ffi_func :hw_inw,    [:long], :long
  ffi_func :hw_outl,   %i[long long], :void
  ffi_func :hw_inl,    [:long], :long
  ffi_func :hw_poke8,  %i[long long], :void
  ffi_func :hw_peek8,  [:long], :long
  ffi_func :hw_poke16, %i[long long], :void
  ffi_func :hw_peek16, [:long], :long
  ffi_func :hw_poke32, %i[long long], :void
  ffi_func :hw_peek32, [:long], :long
  ffi_func :hw_poke64, %i[long long], :void
  ffi_func :hw_sti,    [], :void
  ffi_func :hw_hlt,    [], :void
  ffi_func :hw_ticks,  [], :long
  ffi_func :hw_key,    [], :long
  ffi_func :hw_mouse,  [], :long
  ffi_func :hw_map,    %i[long long], :long
  ffi_func :hw_viewport_width,  [], :long
  ffi_func :hw_viewport_height, [], :long
  ffi_func :hw_dma,    [:long], :long
  ffi_func :hw_stat,   [:long], :long
  ffi_func :hw_stdout, [], :long
end

# The hardware for irb, which can call compiled methods but not C functions
module Port
  def self.inb(port) = HW.hw_inb(port)
  def self.outb(port, value) = HW.hw_outb(port, value)
  def self.inw(port) = HW.hw_inw(port)
  def self.outw(port, value) = HW.hw_outw(port, value)
  def self.inl(port) = HW.hw_inl(port)
  def self.outl(port, value) = HW.hw_outl(port, value)
  def self.peek32(address) = HW.hw_peek32(address)
  def self.poke32(address, value) = HW.hw_poke32(address, value)
  def self.ticks = HW.hw_ticks
end

# COM1, for the kernel's log. The last lines are also kept in memory, for
# System Monitor.
module Serial
  KEPT_LINES = 200
  @lines = []

  # the newest lines of the log, oldest first
  def self.lines = @lines

  def self.log(text)
    text.split("\n").each { |line| @lines << line }
    @lines.shift while @lines.size > KEPT_LINES
    "#{text}\n".each_byte do |b|
      nil while HW.hw_inb(0x3FD) & 0x20 == 0
      HW.hw_outb(0x3F8, b)
    end
  end
end

# The hardware clock keeps UTC. Clock.offset moves it to local time, and
# Clock.label formats it the way Settings asks for.
module Clock
  MINUTES_PER_DAY = 1440
  MONTH_DAYS = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].freeze
  MIN_OFFSET = -720 # UTC-12:00
  MAX_OFFSET = 840 # UTC+14:00

  @offset = 0
  @twelve_hour = false
  @show_seconds = false

  # local time minus UTC, in minutes
  def self.offset = @offset

  def self.offset=(minutes)
    @offset = minutes.clamp(MIN_OFFSET, MAX_OFFSET)
  end

  def self.twelve_hour = @twelve_hour

  def self.twelve_hour=(enabled)
    @twelve_hour = enabled
  end

  def self.show_seconds = @show_seconds

  def self.show_seconds=(enabled)
    @show_seconds = enabled
  end

  def self.cmos(reg)
    HW.hw_outb(0x70, reg)
    v = HW.hw_inb(0x71)
    ((v >> 4) * 10) + (v & 15)
  end

  # Local minutes counted from the midnight of the UTC day: below 0 the
  # local date is the day before, from MINUTES_PER_DAY on the day after.
  def self.shifted_minutes = (cmos(4) * 60) + cmos(2) + @offset
  def self.minute_of_day = (shifted_minutes + MINUTES_PER_DAY) % MINUTES_PER_DAY

  def self.hour = minute_of_day / 60
  def self.minute = minute_of_day % 60
  def self.second = cmos(0)

  # the local date: [year, month, day]
  def self.date
    year = 2000 + cmos(9)
    month = cmos(8)
    day = cmos(7)
    shifted = shifted_minutes
    return day_before(year, month, day) if shifted < 0
    return day_after(year, month, day) if shifted >= MINUTES_PER_DAY

    [year, month, day]
  end

  def self.year = date[0]
  def self.month = date[1]
  def self.day = date[2]

  def self.leap?(year) = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  def self.days_in(year, month) = month == 2 && leap?(year) ? 29 : MONTH_DAYS[month - 1]

  def self.day_before(year, month, day)
    return [year, month, day - 1] if day > 1
    return [year - 1, 12, 31] if month == 1

    [year, month - 1, days_in(year, month - 1)]
  end

  def self.day_after(year, month, day)
    return [year, month, day + 1] if day < days_in(year, month)
    return [year + 1, 1, 1] if month == 12

    [year, month + 1, 1]
  end

  # the local date as "2026-12-12"
  def self.date_label
    year, month, day = date
    format('%04d-%02d-%02d', year, month, day)
  end

  def self.now = "#{date_label} #{hms}"

  def self.hm = format('%02d:%02d', hour, minute)
  def self.hms = format('%02d:%02d:%02d', hour, minute, second)

  # the time as the taskbar shows it: "15:07", "15:07:09", "3:07 PM" or "3:07:09 PM"
  def self.label
    minutes = minute_of_day
    seconds = @show_seconds ? format(':%02d', second) : ''
    return format('%02d:%02d%s', minutes / 60, minutes % 60, seconds) unless @twelve_hour

    hour12 = (((minutes / 60) + 11) % 12) + 1
    format('%d:%02d%s %s', hour12, minutes % 60, seconds, minutes < 720 ? 'AM' : 'PM')
  end

  # the offset as "UTC+05:30"
  def self.zone_name
    minutes = @offset.abs
    format('UTC%s%02d:%02d', @offset < 0 ? '-' : '+', minutes / 60, minutes % 60)
  end
end

module PCI
  DISPLAY = 3 # the device class of graphics cards

  NAMES = { 0x80861237 => 'Intel 440FX host bridge', 0x80867000 => 'Intel PIIX3 ISA bridge',
            0x80867010 => 'Intel PIIX3 IDE', 0x80867111 => 'Intel PIIX4 IDE', 0x80867113 => 'Intel PIIX4 ACPI',
            0x12341111 => 'QEMU standard VGA', 0x80eebeef => 'VirtualBox graphics',
            0x15ad0405 => 'VMware SVGA II graphics', 0x80eecafe => 'VirtualBox guest service',
            0x8086100e => 'Intel e1000 network',
            0x80862415 => 'Intel AC97 audio', 0x10ec8139 => 'Realtek RTL8139 network' }.freeze

  # a device is dev * 8 + fn on bus 0
  def self.read(device, offset)
    HW.hw_outl(0xCF8, 0x80000000 | (device << 8) | (offset & 0xFC))
    HW.hw_inl(0xCFC)
  end

  def self.write(device, offset, value)
    HW.hw_outl(0xCF8, 0x80000000 | (device << 8) | (offset & 0xFC))
    HW.hw_outl(0xCFC, value)
  end

  # the first device with this vendor and device id, or -1
  def self.find(vendor, id)
    256.times do |d|
      v = read(d, 0)
      return d if (v & 0xFFFF) == vendor && (v >> 16) == id
    end
    -1
  end

  # the first device of this class (such as DISPLAY), or -1
  def self.find_class(wanted)
    256.times do |device|
      next if read(device, 0) == 0xFFFFFFFF
      return device if ((read(device, 8) >> 24) & 0xFF) == wanted
    end
    -1
  end

  # The address of the device's first memory region. Graphics cards differ in
  # which register holds their video memory: QEMU's and VirtualBox's own in
  # the first, the VMware card VirtualBox also offers in the second.
  def self.memory_bar(device)
    6.times do |n|
      value = read(device, 0x10 + (n * 4))
      return value & 0xFFFFFFF0 if value.nobits?(1) && value > 0xFFFFF
    end
    0
  end

  # base address register n (its address; for an I/O BAR, the port)
  def self.bar(device, n)
    v = read(device, 0x10 + (n * 4))
    (v & 1) == 1 ? (v & 0xFFFC) : (v & 0xFFFFFFF0)
  end

  # lets the device answer I/O and memory accesses and do DMA
  def self.enable(device)
    write(device, 4, read(device, 4) | 7)
  end

  def self.scan
    found = []
    256.times do |d|
      id = read(d, 0)
      next if id == 0xFFFFFFFF

      key = ((id & 0xFFFF) << 16) | (id >> 16)
      found << format('00:%02x.%d  %04x:%04x  %s', d >> 3, d & 7, key >> 16, key & 0xFFFF, NAMES.fetch(key, '?'))
    end
    found
  end
end
