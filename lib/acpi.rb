# The firmware's ACPI tables, as far as the timer needs them: where the ACPI
# power-management timer and the HPET are, and whether the PC says it has no
# CMOS clock. Every PC since about 2000 has these tables; they tell what the
# chipset has instead of what a PC had in 1984.
#
# The tables start at the RSDP. A BIOS keeps it in its own area below 1 MB.
# UEFI firmware keeps it wherever it likes and tells only its own programs;
# GRUB passes it on with multiboot 2, not with the multiboot 1 RubyOS boots
# with. But the memory map GRUB passes does name the memory the firmware keeps
# its ACPI tables in, and the RSDP is usually there too: so that is searched
# next.
module Acpi
  RSDP_LOW = 0x20445352 # "RSD " and "PTR ", the RSDP's signature
  RSDP_HIGH = 0x20525450
  FADT = 0x50434146 # "FACP"
  HPET = 0x54455048 # "HPET"
  HEADER_SIZE = 36 # of every table but the RSDP
  REVISION_AT = 8 # in that header

  BIOS_AREA = 0xE0000 # to 0xFFFFF, where a BIOS puts the RSDP
  BIOS_AREA_SIZE = 0x20000
  EBDA_SEGMENT = 0x40E # where the BIOS notes its extended data area
  EBDA_SIZE = 1024 # the part of it the RSDP may be in

  MULTIBOOT_HAS_MEMORY_MAP = 0x40
  ACPI_RECLAIMABLE = 3 # the memory map's types: the firmware's ACPI tables,
  ACPI_NVS = 4 # and memory it keeps for itself across sleep
  FIRMWARE_MEMORY = [ACPI_RECLAIMABLE, ACPI_NVS].freeze
  MAX_SEARCHED = 0x400000 # bytes of each such region searched: the RSDP is near its start
  LOW_MEMORY = 0x40000000 # below 1 GB everything is mapped already (boot.S)

  # the FADT's fields
  PM_TIMER_PORT_AT = 76
  PM_TIMER_LENGTH_AT = 91
  BOOT_FLAGS_AT = 109
  FLAGS_AT = 112
  EXTENDED_PM_TIMER_AT = 208 # its 64-bit address, ACPI 2 on
  NO_CMOS_CLOCK = 0x20 # in the boot flags
  PM_TIMER_32_BITS = 0x100 # in the flags
  IO_SPACE = 1 # a generic address's space: I/O ports

  @searched = false
  @rsdp = 0
  @fadt = 0
  @hpet = 0

  # the RSDP's address, or 0 when there is none to be found
  def self.rsdp
    search
    @rsdp
  end

  # The port of the PM timer, or 0. It counts at 3.579545 MHz, in 24 or 32 bits.
  def self.pm_timer_port
    search
    return 0 if @fadt == 0 || HW.hw_peek8(@fadt + PM_TIMER_LENGTH_AT) != 4

    port = HW.hw_peek32(@fadt + PM_TIMER_PORT_AT)
    return port if port != 0
    return 0 if table_length(@fadt) < EXTENDED_PM_TIMER_AT + 12 || HW.hw_peek8(@fadt + EXTENDED_PM_TIMER_AT) != IO_SPACE

    HW.hw_peek32(@fadt + EXTENDED_PM_TIMER_AT + 4) & 0xFFFF
  end

  def self.pm_timer_32_bits?
    search
    @fadt != 0 && HW.hw_peek32(@fadt + FLAGS_AT) & PM_TIMER_32_BITS != 0
  end

  # the HPET's registers (memory), or 0
  def self.hpet_base
    search
    return 0 if @hpet == 0 || HW.hw_peek8(@hpet + 40) != 0 # its generic address: memory

    read64(@hpet + 44)
  end

  # ACPI's "this PC has no CMOS clock" (some machines without legacy devices)
  def self.no_cmos_clock?
    search
    @fadt != 0 && HW.hw_peek8(@fadt + REVISION_AT) >= 2 && HW.hw_peek8(@fadt + BOOT_FLAGS_AT) & NO_CMOS_CLOCK != 0
  end

  # for the kernel's log: what was found
  def self.summary
    return 'acpi: no RSDP found' if rsdp == 0

    format('acpi: RSDP at 0x%x, PM timer port 0x%x, HPET at 0x%x', rsdp, pm_timer_port, hpet_base)
  end

  def self.search
    return if @searched

    @searched = true
    @rsdp = find_rsdp
    return if @rsdp == 0

    @fadt = find_table(FADT)
    @hpet = find_table(HPET)
  end

  def self.find_rsdp
    ebda = HW.hw_peek16(EBDA_SEGMENT) << 4
    found = ebda > 0x80000 && ebda < 0xA0000 ? scan(ebda, EBDA_SIZE) : 0
    found = scan(BIOS_AREA, BIOS_AREA_SIZE) if found == 0
    found = scan_firmware_memory if found == 0
    found
  end

  # the RSDP in the ACPI memory the boot loader's memory map names, or 0
  def self.scan_firmware_memory
    info = HW.hw_multiboot
    return 0 if info == 0 || HW.hw_peek32(info) & MULTIBOOT_HAS_MEMORY_MAP == 0

    entry = HW.hw_peek32(info + 48)
    finish = entry + HW.hw_peek32(info + 44)
    while entry < finish
      kind = HW.hw_peek32(entry + 20)
      if FIRMWARE_MEMORY.include?(kind)
        found = scan_region(read64(entry + 4), read64(entry + 12))
        return found if found != 0
      end
      entry += HW.hw_peek32(entry) + 4
    end
    0
  end

  def self.scan_region(start, length)
    length = MAX_SEARCHED if length > MAX_SEARCHED
    return 0 if start + length > LOW_MEMORY && HW.hw_map(start, length) == 0

    scan(start, length)
  end

  # the first RSDP in this memory (on a 16-byte boundary, with a valid checksum), or 0
  def self.scan(start, length)
    address = (start + 15) & ~15
    finish = start + length - 20
    while address <= finish
      return address if rsdp_at?(address)

      address += 16
    end
    0
  end

  def self.rsdp_at?(address)
    HW.hw_peek32(address) == RSDP_LOW && HW.hw_peek32(address + 4) == RSDP_HIGH && checksum_ok?(address, 20)
  end

  def self.checksum_ok?(address, length)
    sum = 0
    i = 0
    while i < length
      sum += HW.hw_peek8(address + i)
      i += 1
    end
    sum & 0xFF == 0
  end

  # The address of the table with this signature, or 0. ACPI 2 lists the
  # tables in the XSDT, with 64-bit addresses; ACPI 1 in the RSDT, with 32.
  def self.find_table(signature)
    revision = HW.hw_peek8(@rsdp + 15)
    xsdt = revision >= 2 ? read64(@rsdp + 24) : 0
    return find_in(xsdt, 8, signature) if xsdt != 0

    find_in(HW.hw_peek32(@rsdp + 16), 4, signature)
  end

  def self.find_in(root, entry_size, signature)
    return 0 unless mapped_table?(root)

    entry = root + HEADER_SIZE
    finish = root + table_length(root)
    while entry + entry_size <= finish
      table = entry_size == 8 ? read64(entry) : HW.hw_peek32(entry)
      return table if mapped_table?(table) && HW.hw_peek32(table) == signature

      entry += entry_size
    end
    0
  end

  # makes the table readable; false for one that isn't there
  def self.mapped_table?(address)
    return false if address == 0

    return false if address >= LOW_MEMORY && HW.hw_map(address, HEADER_SIZE) == 0

    length = table_length(address)
    return false if length < HEADER_SIZE || length > 0x100000

    address < LOW_MEMORY || HW.hw_map(address, length) != 0
  end

  def self.table_length(address) = HW.hw_peek32(address + 4)

  # (a physical address has fewer than 64 bits: the top bit is dropped, so the Integer can't overflow)
  def self.read64(address) = HW.hw_peek32(address) | ((HW.hw_peek32(address + 4) & 0x7FFFFFFF) << 32)
end
