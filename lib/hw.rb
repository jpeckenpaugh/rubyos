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
  ffi_func :hw_map_screen, %i[long long], :long
  ffi_func :hw_boot_info, [:long], :long
  ffi_func :hw_viewport_width,  [], :long
  ffi_func :hw_viewport_height, [], :long
  ffi_func :hw_dma,    [:long], :long
  ffi_func :hw_stat,   [:long], :long
  ffi_func :hw_stdout, [], :long
  ffi_func :hw_rdmsr,  [:long], :long
  ffi_func :hw_wrmsr,  %i[long long], :void
  ffi_func :hw_multiboot, [], :long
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

  # a register of the CMOS clock, as a number (lib/rtc.rb)
  def self.cmos(reg) = CmosRtc.read(reg)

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

# The PCI bus. A device is named by the bits of its configuration address:
# bus << 8 | slot << 3 | function. On bus 0 that is slot * 8 + function.
module PCI
  DISPLAY = 3 # the device class of graphics cards
  BUSES = 256
  SLOTS = 32
  MULTI_FUNCTION = 0x80 # in the header type: functions 1 to 7 may exist
  # Device memory from 1 TB up can't be mapped: the kernel's heap has those
  # addresses (VBASE in kernel.c). A device there is treated as unset.
  # The top 32 bits of 1 TB (0x100); a 64-bit literal would not fit wasm32's Integer.
  MAPPABLE_TOP = 0x100

  NAMES = { 0x80861237 => 'Intel 440FX host bridge', 0x80867000 => 'Intel PIIX3 ISA bridge',
            0x80867010 => 'Intel PIIX3 IDE', 0x80867111 => 'Intel PIIX4 IDE', 0x80867113 => 'Intel PIIX4 ACPI',
            0x12341111 => 'QEMU standard VGA', 0x80eebeef => 'VirtualBox graphics',
            0x15ad0405 => 'VMware SVGA II graphics', 0x80eecafe => 'VirtualBox guest service',
            0x8086100e => 'Intel e1000 network',
            0x80862415 => 'Intel AC97 audio', 0x10ec8139 => 'Realtek RTL8139 network' }.freeze

  @devices = []
  @scanned = false

  def self.read(device, offset)
    HW.hw_outl(0xCF8, 0x80000000 | (device << 8) | (offset & 0xFC))
    HW.hw_inl(0xCFC)
  end

  def self.write(device, offset, value)
    HW.hw_outl(0xCF8, 0x80000000 | (device << 8) | (offset & 0xFC))
    HW.hw_outl(0xCFC, value)
  end

  # Every device on every bus, looked for once: a PC puts its cards behind
  # bridges, on buses other than 0.
  def self.devices
    scan_buses unless @scanned
    @devices
  end

  def self.scan_buses
    @scanned = true
    bus = 0
    while bus < BUSES
      slot = 0
      while slot < SLOTS
        add_slot((bus << 8) | (slot << 3))
        slot += 1
      end
      bus += 1
    end
  end

  # Function 0 of a slot, then 1 to 7 if the header type says there are more.
  # A single-function device may answer on all eight, so they are not asked.
  def self.add_slot(first)
    return if absent?(first)

    @devices << first
    return if (header_type(first) & MULTI_FUNCTION) == 0

    function = 1
    while function < 8
      @devices << (first + function) unless absent?(first + function)
      function += 1
    end
  end

  # an empty place on the bus reads all ones
  def self.absent?(device) = (read(device, 0) & 0xFFFF) == 0xFFFF
  def self.header_type(device) = (read(device, 0x0C) >> 16) & 0xFF

  # the first device with this vendor and device id, or -1
  def self.find(vendor, id)
    devices.each do |device|
      v = read(device, 0)
      return device if (v & 0xFFFF) == vendor && ((v >> 16) & 0xFFFF) == id
    end
    -1
  end

  # the first device of this class (such as DISPLAY), or -1
  def self.find_class(wanted)
    devices.each do |device|
      return device if ((read(device, 8) >> 24) & 0xFF) == wanted
    end
    -1
  end

  # the first device of this vendor with one of these ids and of this class
  # (such as 2 for network cards), or -1
  def self.find_any(vendor, ids, wanted)
    devices.each do |device|
      id = read(device, 0)
      next unless (id & 0xFFFF) == vendor && ids.include?((id >> 16) & 0xFFFF)
      return device if ((read(device, 8) >> 24) & 0xFF) == wanted
    end
    -1
  end

  # Every device of this class, subclass and programming interface (such as
  # 0x010802, NVMe), on any bus, in bus order.
  def self.all_of(class_code) = matching(class_code, 8)

  # every device of this class and subclass (such as 0x0403, HD Audio)
  def self.all_of_subclass(class_and_subclass) = matching(class_and_subclass, 16)

  # the devices whose class register, shifted right by this much, is wanted
  def self.matching(wanted, shift)
    found = []
    devices.each { |device| found << device if (read(device, 8) >> shift) == wanted }
    found
  end

  # The address of the device's first memory region. Graphics cards differ in
  # which register holds their video memory: QEMU's and VirtualBox's own in
  # the first, the VMware card VirtualBox also offers in the second.
  def self.memory_bar(device)
    n = 0
    while n < 6
      low = read(device, 0x10 + (n * 4))
      if low.nobits?(1)
        address = memory_address(device, n, low)
        return address if address > 0xFFFFF

        n += 1 if wide?(low) # its second register holds the high half, not a region
      end
      n += 1
    end
    0
  end

  # a memory region with a 64-bit address takes two registers
  def self.wide?(low) = (low & 6) == 4

  # the address of memory region n, whose register reads low; on a PC it may lie above 4 GB
  def self.memory_address(device, n, low)
    address = low & 0xFFFFFFF0
    return address unless wide?(low) && n < 5

    top = read(device, 0x10 + ((n + 1) * 4))
    return 0 if top >= MAPPABLE_TOP

    address | (top << 32)
  end

  # the address of memory region n, which may lie above 4 GB; 0 when the
  # register holds I/O ports or the firmware left it unset
  def self.memory_region(device, n)
    low = read(device, 0x10 + (n * 4))
    low.anybits?(1) ? 0 : memory_address(device, n, low)
  end

  # base address register n (its address; for an I/O BAR, the port)
  def self.bar(device, n)
    v = read(device, 0x10 + (n * 4))
    (v & 1) == 1 ? (v & 0xFFFC) : memory_address(device, n, v)
  end

  # lets the device answer I/O and memory accesses and do DMA
  def self.enable(device)
    write(device, 4, read(device, 4) | 7)
  end

  # Memory access and DMA on, the device's interrupt off: the storage drivers
  # poll, and an interrupt nobody handles must not fire.
  def self.enable_polled(device)
    write(device, 4, (read(device, 4) & 0xFFFF) | 0x0406)
  end

  def self.scan
    devices.map do |device|
      id = read(device, 0)
      vendor = id & 0xFFFF
      product = (id >> 16) & 0xFFFF
      key = (vendor << 16) | product
      format('%02x:%02x.%d  %04x:%04x  %s', device >> 8, (device >> 3) & 31, device & 7,
             vendor, product, NAMES.fetch(key, '?'))
    end
  end
end
