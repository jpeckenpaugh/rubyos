# The CMOS clock (MC146818 and what chipsets made of it): seconds, minutes,
# hours, the date. QEMU's gives them the common way, in BCD and 24 hours;
# real firmware may set binary numbers or 12 hours instead, which register B
# says. And while the chip updates the time, once a second, it may give half
# the old and half the new: register A says when that is about to happen.
module CmosRtc
  INDEX = 0x70
  DATA = 0x71
  SECONDS = 0
  HOURS = 4
  STATUS_A = 0x0A
  STATUS_B = 0x0B
  UPDATING = 0x80 # in A: an update starts within 244 µs, or is under way
  BINARY = 0x04 # in B: binary numbers, not BCD
  HOURS_24 = 0x02 # in B: 0 to 23 hours, not 1 to 12 with PM in the top bit
  PM = 0x80 # in the hours, in 12-hour mode
  ABSENT = 0xFF # what a missing chip reads as
  UPDATE_WAIT = 100_000 # reads of A at most; an update takes under 2 ms
  SECOND_WAIT = 10_000_000 # reads at most while waiting for the next second (lib/timer.rb)
  DIVIDER = 0x70 # in A: the oscillator's divider chain,
  DIVIDER_RUNNING = 0x20 # counting seconds from 32.768 kHz

  # the register's value as a number, whatever the chip's mode
  def self.read(register)
    wait_for_update
    value = raw(register)
    return 0 if value == ABSENT

    status = raw(STATUS_B)
    return hour(value, status) if register == HOURS

    number(value, status)
  end

  # the register as the chip gives it (the top bit of the index stays 0: it would turn the NMI off)
  def self.raw(register)
    HW.hw_outb(INDEX, register & 0x7F)
    HW.hw_inb(DATA)
  end

  def self.updating? = raw(STATUS_A) & UPDATING != 0

  # until the chip is not about to update; at most UPDATE_WAIT reads, so a chip stuck in an update can't stop the system
  def self.wait_for_update
    reads = 0
    reads += 1 while reads < UPDATE_WAIT && updating?
  end

  def self.running? = raw(STATUS_A) & DIVIDER == DIVIDER_RUNNING

  def self.number(value, status) = status & BINARY == 0 ? from_bcd(value) : value
  def self.from_bcd(value) = ((value >> 4) * 10) + (value & 15)

  # the hours register in 0 to 23: in 12-hour mode 12 AM is 0 and 12 PM is 12
  def self.hour(value, status)
    return number(value, status) if status & HOURS_24 != 0

    hours = number(value & 0x7F, status) % 12
    value & PM == 0 ? hours : hours + 12
  end
end
