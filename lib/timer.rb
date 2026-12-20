# The timer: 100 interrupts a second, which HW.hw_ticks counts (kernel.c).
#
# Every PC had the PIT (8254) for that, and virtual machines still do. Some new
# PCs switch it off, so the timer here is the one in the processor itself:
# the local APIC's. Its rate differs from PC to PC and nothing says what it
# is, so it is measured first against a clock of known rate: the ACPI
# PM timer or the HPET when the ACPI tables name them (lib/acpi.rb), else the
# CMOS clock's seconds. The PIT stays as the fallback, for a PC where none of
# that works, and for the browser, which has no local APIC.
#
# The keyboard and the mouse still interrupt through the PICs (8259): the
# local APIC passes their interrupts on as it did when the firmware handed
# over ("virtual wire").
#
# "timer=pit", "timer=pmtimer", "timer=hpet" or "timer=rtc" on the kernel's
# command line picks one, to try them out on a PC that misbehaves.
module SystemTimer
  HZ = 100
  PIT_HZ = 1_193_182
  MIN_COUNT = 100 # counts of the local APIC per tick; fewer would be no timer to trust
  MAX_COUNT = 0xFFFFFFFF
  CALIBRATION_DIVISOR = 10 # the reference clocks are watched for a tenth of a second
  PAIR_TRIES = 8
  RTC_SECONDS = 4 # tries at most to measure a second of the CMOS clock
  RTC_PRECISION = 5000 # a second is good when known to 1/5000 (200 µs)
  MULTIBOOT_HAS_COMMAND_LINE = 0x04

  @source = 'PIT'
  @apic_count = 0 # the local APIC's counts per tick; 0 while the PIT is the timer

  # where the ticks come from: "PIT" or "local APIC"
  def self.source = @source
  def self.local_apic? = @apic_count > 0

  # sets the interrupt controllers and the timer up, and lets interrupts in
  def self.start
    choice = command_line_choice
    @apic_count = choice == 'pit' ? 0 : apic_calibrated(choice)
    Pics.setup(local_apic?)
    if local_apic?
      LocalApic.start_periodic(@apic_count)
      @source = 'local APIC'
    else
      start_pit
    end
    HW.hw_sti
  end

  def self.start_pit
    divisor = PIT_HZ / HZ
    HW.hw_outb(0x43, 0x36) # channel 0, low and high byte, square wave
    HW.hw_outb(0x40, divisor & 0xFF)
    HW.hw_outb(0x40, divisor >> 8)
    Serial.log 'timer: PIT, 100 Hz'
  end

  # The local APIC's counts per tick, or 0 when there is no local APIC or no
  # clock to measure it by.
  def self.apic_calibrated(choice)
    return 0 unless LocalApic.present?

    LocalApic.setup
    Serial.log Acpi.summary
    count = 0
    count = measured('ACPI PM timer', pm_timer) if allowed?(choice, 'pmtimer')
    count = measured('HPET', hpet) if count == 0 && allowed?(choice, 'hpet')
    count = measured_by_rtc if count == 0 && allowed?(choice, 'rtc')
    count
  end

  def self.allowed?(choice, clock) = choice == 'auto' || choice == clock

  # counts per tick by this clock, after a log line on the result; 0 when it failed
  def self.measured(name, counter)
    return 0 unless counter.counting?

    count = by_counter(counter)
    report(name, count)
  end

  def self.report(name, count)
    if count < MIN_COUNT || count > MAX_COUNT
      Serial.log "timer: local APIC not usable by #{name} (#{count} a tick)"
      return 0
    end
    Serial.log "timer: local APIC, #{count} counts a tick, measured by the #{name}"
    count
  end

  def self.pm_timer
    port = Acpi.pm_timer_port
    ReferenceCounter.new(3_579_545, port, 0, Acpi.pm_timer_32_bits? ? 0xFFFFFFFF : 0xFFFFFF)
  end

  # The HPET, its main counter running (the firmware may have left it
  # stopped). Its rate is in its first register, as femtoseconds a count.
  def self.hpet
    base = Acpi.hpet_base
    return ReferenceCounter.new(1, 0, 0, 0) if base == 0

    return ReferenceCounter.new(1, 0, 0, 0) if HW.hw_map(base, 0x400) == 0 # at 1 TB or above

    period = HW.hw_peek32(base + 4)
    # an HPET counts at 10 MHz or more, a period of at most 100 ns; a missing one reads all ones
    return ReferenceCounter.new(1, 0, 0, 0) if period < 1_000_000 || period > 100_000_000

    HW.hw_poke32(base + 0x10, HW.hw_peek32(base + 0x10) | 1) # ENABLE_CNF
    ReferenceCounter.new(1_000_000_000_000_000 / period, 0, base + 0xF0, 0xFFFFFFFF)
  end

  # The local APIC's counts while the counter counts a tenth of a second.
  # Each end is a pair of readings, one of each (paired_reading).
  def self.by_counter(counter)
    LocalApic.start_counting
    counter_start, apic_start = paired_reading(counter)
    return 0 unless counter.reached?(counter_start, counter.hz / CALIBRATION_DIVISOR)

    counter_end, apic_end = paired_reading(counter)
    elapsed = counter.since_value(counter_start, counter_end)
    return 0 if elapsed == 0

    (apic_start - apic_end) * counter.hz / (elapsed * HZ)
  end

  # The counter's value and the local APIC's count at the same moment, as
  # near as can be: the APIC is read between two reads of the counter, which
  # are tried a few times, and the closest two win. An interrupt the firmware
  # keeps to itself (SMI), or an emulator's pause, between them would
  # otherwise go into the measurement.
  def self.paired_reading(counter)
    best_gap = MAX_COUNT + 1 # more than any gap
    best_value = 0
    best_count = 0
    PAIR_TRIES.times do
      before = counter.read
      count = LocalApic.read(LocalApic::CURRENT_COUNT)
      gap = counter.since(before)
      next if gap >= best_gap

      best_gap = gap
      best_value = counter.advanced(before, gap / 2)
      best_count = count
    end
    [best_value, best_count]
  end

  # The local APIC's counts in one second of the CMOS clock, from one change
  # of its seconds to the next. Where a change was seen late (the firmware or
  # an emulator took the processor away between two reads), the second is
  # measured again, a few times at most; the most exact one counts.
  def self.measured_by_rtc
    return 0 if Acpi.no_cmos_clock? || !CmosRtc.running?

    LocalApic.start_counting
    start, start_doubt = apic_count_at_next_second
    best = 0
    best_doubt = 0
    RTC_SECONDS.times do
      break if start < 0

      finish, finish_doubt = apic_count_at_next_second
      break if finish < 0

      second = start - finish
      doubt = start_doubt + finish_doubt
      if best == 0 || doubt < best_doubt
        best = second
        best_doubt = doubt
      end
      break if best_doubt * RTC_PRECISION <= best

      start = finish
      start_doubt = finish_doubt
    end
    best == 0 ? 0 : report('CMOS clock', best / HZ)
  end

  # The local APIC's count when the CMOS clock's seconds change next (when
  # its update ends), and how uncertain that is: the change lies between
  # two reads of the seconds, and the count given is the middle of the
  # counts at those reads. -1 if they don't change in CmosRtc::SECOND_WAIT reads.
  def self.apic_count_at_next_second
    CmosRtc.wait_for_update
    seconds = CmosRtc.raw(CmosRtc::SECONDS)
    before = LocalApic.read(LocalApic::CURRENT_COUNT)
    reads = 0
    while reads < CmosRtc::SECOND_WAIT
      changed = !CmosRtc.updating? && CmosRtc.raw(CmosRtc::SECONDS) != seconds
      count = LocalApic.read(LocalApic::CURRENT_COUNT)
      return [(before + count) / 2, before - count] if changed

      before = count
      reads += 1
    end
    [-1, 0]
  end

  # "auto", or what "timer=" on the kernel's command line says
  def self.command_line_choice
    choice = 'auto'
    command_line.split.each do |word|
      choice = word[6, word.size - 6] if word.start_with?('timer=')
    end
    choice
  end

  # the command line the boot loader gave, or ""
  def self.command_line
    info = HW.hw_multiboot
    return '' if info == 0 || HW.hw_peek32(info) & MULTIBOOT_HAS_COMMAND_LINE == 0

    address = HW.hw_peek32(info + 16)
    text = +''
    while text.size < 255
      byte = HW.hw_peek8(address + text.size)
      break if byte == 0

      text << byte.chr
    end
    text
  end
end

# A counter that counts at a known rate by itself: the ACPI PM timer (a
# port) or the HPET's main counter (memory). A missing one never changes.
class ReferenceCounter
  MAX_READS = 20_000_000 # in a wait: a tenth of a second takes far fewer
  START_READS = 100_000 # reads to see it count at all

  attr_reader :hz

  def initialize(hertz, port, address, mask)
    @hz = hertz
    @port = port
    @address = address
    @mask = mask
  end

  def read = @port == 0 ? HW.hw_peek32(@address) & @mask : HW.hw_inl(@port) & @mask

  # counts since start, across the counter's overflow
  def since(start) = since_value(start, read)

  def counting?
    return false if @port == 0 && @address == 0

    first = read
    reads = 0
    reads += 1 while reads < START_READS && read == first
    reads < START_READS
  end

  # counts from start to value, across the counter's overflow
  def since_value(start, value) = (value - start) & @mask

  # the counter's value this many counts after start
  def advanced(start, counts) = (start + counts) & @mask

  # waits until the counter has counted this far from start; false if it doesn't in MAX_READS reads
  def reached?(start, counts)
    reads = 0
    reads += 1 while reads < MAX_READS && since(start) < counts
    reads < MAX_READS
  end
end

# The processor's own interrupt controller, with its timer. Its registers are
# memory at the address in MSR 0x1B, or MSRs from 0x800 on when the firmware
# left it in x2APIC mode.
module LocalApic
  BASE_MSR = 0x1B
  GLOBALLY_ENABLED = 0x800 # in the base MSR
  X2APIC_MODE = 0x400
  X2APIC_MSRS = 0x800
  TASK_PRIORITY = 0x80
  SPURIOUS = 0xF0
  SOFTWARE_ENABLED = 0x100
  SPURIOUS_VECTOR = 0xFF # kernel.c: an interrupt that turned out to be none
  LVT_TIMER = 0x320
  LVT_LINT0 = 0x350
  LVT_LINT1 = 0x360
  EXTERNAL = 0x700 # LINT0 delivers what the PICs send (virtual wire)
  NMI = 0x400 # LINT1 delivers the non-maskable interrupt
  MASKED = 0x10000
  PERIODIC = 0x20000
  INITIAL_COUNT = 0x380
  CURRENT_COUNT = 0x390
  DIVIDE = 0x3E0
  DIVIDE_BY_16 = 0x3
  TIMER_VECTOR = 48 # kernel.c's on_apic_timer
  FULL_COUNT = 0xFFFFFFFF

  @msr = 0

  # the browser's hw_rdmsr gives 0: no local APIC there
  def self.present?
    @msr = HW.hw_rdmsr(BASE_MSR)
    @msr & GLOBALLY_ENABLED != 0
  end

  def self.x2apic? = @msr & X2APIC_MODE != 0
  def self.base = @msr & 0xFFFFFFFFFF000

  def self.read(register)
    return HW.hw_rdmsr(X2APIC_MSRS + (register >> 4)) & 0xFFFFFFFF if x2apic?

    HW.hw_peek32(base + register)
  end

  def self.write(register, value)
    if x2apic?
      HW.hw_wrmsr(X2APIC_MSRS + (register >> 4), value)
    else
      HW.hw_poke32(base + register, value)
    end
  end

  # Microseconds since boot: the ticks, and how far the timer has counted
  # down into the current one; its initial count is the counts a tick.
  # (PreciseTime does the same with the PIT.) Kept here, not in SystemTimer:
  # with SystemTimer's @apic_count in the result Spinel refused the build.
  def self.micros_since_boot
    tick = HW.hw_ticks
    into_tick = counted_into_tick
    while HW.hw_ticks != tick # an interrupt in between: the count belongs to another tick
      tick = HW.hw_ticks
      into_tick = counted_into_tick
    end
    (tick * 10_000) + (into_tick * 10_000 / per_tick)
  end

  def self.per_tick = [read(INITIAL_COUNT), 1].max

  # how far the timer has counted down into the current tick
  def self.counted_into_tick
    counted = read(INITIAL_COUNT) - read(CURRENT_COUNT)
    counted.clamp(0, per_tick)
  end

  # enabled, every priority let through, the PICs' interrupts passed on, the timer stopped
  def self.setup
    HW.hw_map(base, 0x1000) unless x2apic?
    write(TASK_PRIORITY, 0)
    write(SPURIOUS, SOFTWARE_ENABLED | SPURIOUS_VECTOR)
    write(LVT_LINT0, EXTERNAL)
    write(LVT_LINT1, NMI)
    write(LVT_TIMER, MASKED)
    write(DIVIDE, DIVIDE_BY_16)
  end

  # counts down from the top, without an interrupt: for measuring it
  def self.start_counting
    write(LVT_TIMER, MASKED)
    write(INITIAL_COUNT, FULL_COUNT)
  end

  def self.counted = FULL_COUNT - read(CURRENT_COUNT)

  # an interrupt every count counts, again and again
  def self.start_periodic(count)
    write(LVT_TIMER, PERIODIC | TIMER_VECTOR)
    write(INITIAL_COUNT, count)
  end
end

# The two 8259s: vectors 32 to 47, the keyboard (IRQ 1) and the cascade
# (IRQ 2) let through, the PIT's IRQ 0 too unless the local APIC is the
# timer. RubyOS.main lets the mouse (IRQ 12) through later.
module Pics
  def self.setup(local_apic_timer)
    master_mask = local_apic_timer ? 0xF9 : 0xF8
    [[0x20, 0x11], [0xA0, 0x11], [0x21, 32], [0xA1, 40], [0x21, 4], [0xA1, 2],
     [0x21, 1], [0xA1, 1], [0x21, master_mask], [0xA1, 0xFF]].each { |port, v| HW.hw_outb(port, v) }
  end
end
