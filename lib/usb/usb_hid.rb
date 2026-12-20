# USB keyboards and mice in the boot protocol: the fixed reports every PC
# firmware understands, so no report descriptor needs to be read.
#
# The keyboard's reports become the scancodes a PS/2 keyboard would send
# (set 1, what lib/input.rb decodes), the mouse's become movements for Mouse.

# An interrupt IN endpoint the driver keeps asking for reports.
class UsbPipe
  MOST_ERRORS = 10 # in a row; then the endpoint is given up

  attr_reader :device, :interface, :buffer

  def initialize(device, interface)
    @device = device
    @interface = interface
    @ring = TrbRing.new
    @buffer = UsbMemory.page
    @errors = 0
    @answered = false
  end

  def allocated? = @ring.allocated? && @buffer != 0

  # its memory, for the next device; after its device was forgotten
  def release
    @ring.release
    UsbMemory.give_back(@buffer)
    @buffer = 0
  end

  def index = @interface.endpoint_index
  def length = @interface.packet_size.clamp(1, 64)

  # [context index, packet size, interval, ring], for UsbDevice#configure
  def endpoint = [index, @interface.packet_size, @interface.interval, @ring]

  def ask
    @device.controller.request_report(@device.slot, index, @ring, @buffer, length)
  end

  def answers?(controller, event)
    @device.ready && controller.pci_device == @device.controller.pci_device &&
      event.slot == @device.slot && event.endpoint == index
  end

  # The bytes of a report that came, or an empty Array if the transfer
  # failed. Either way the endpoint is asked for the next one, unless it
  # keeps failing (its device was unplugged, most likely).
  def take(event)
    report = []
    if event.ok?
      @errors = 0
      note_first_answer
      count = length - event.bytes_left
      count.times { |offset| report << HW.hw_peek8(@buffer + offset) }
    else
      @errors += 1
      return report if @errors > MOST_ERRORS

      @device.controller.restart_endpoint(@device.slot, index, @ring)
    end
    ask
    report
  end

  private

  # in the log once: shows that input really comes this way (a PC or VM
  # with PS/2 too may send it there instead)
  def note_first_answer
    return if @answered

    @answered = true
    Serial.log "usb: #{@device.description}: first report from interface #{@interface.number}"
  end
end

# A boot keyboard. Its report is the modifier keys as bits, a reserved byte,
# and up to six keys held down, as HID usage numbers. A key's press and
# release are the difference between two reports.
class UsbKeyboard
  SET_IDLE = 0x0A
  SET_PROTOCOL = 0x0B
  BOOT_PROTOCOL = 0
  CLASS_REQUEST = 0x21
  EXTENDED = 0x100 # the scancode comes after 0xE0
  RELEASED = 0x80
  TOO_MANY_KEYS = 1 # "rollover": every key slot says this

  # PS/2 keyboards repeat a held key by themselves; USB ones leave it to us
  REPEAT_DELAY = 50 # ticks: half a second
  REPEAT_EVERY = 3 # about 30 a second

  # bits 0 to 7 of the first byte: left Ctrl, Shift, Alt, logo, then right
  MODIFIERS = [0x1D, 0x2A, 0x38, EXTENDED | 0x5B, EXTENDED | 0x1D, 0x36, EXTENDED | 0x38, EXTENDED | 0x5C].freeze

  # scancode set 1 for HID usages 0x00 to 0x65 (0: no key RubyOS knows)
  SCANCODES = [
    0, 0, 0, 0, 0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, # 00: -, a to l
    0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C, # 10: m to z
    0x02, 0x03, # 1e: 1, 2
    0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, # 20: 3 to 0
    0x1C, 0x01, 0x0E, 0x0F, 0x39, 0x0C, 0x0D, 0x1A, # 28: Enter, Esc, Backspace, Tab, space, - = [
    0x1B, 0x2B, 0x2B, 0x27, 0x28, 0x29, 0x33, 0x34, 0x35, 0x3A, # 30: ] \ # ; ' ` , . / Caps Lock
    0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58, # 3a: F1 to F12
    EXTENDED | 0x37, 0x46, 0, # 46: Print Screen, Scroll Lock, Pause
    EXTENDED | 0x52, EXTENDED | 0x47, EXTENDED | 0x49, EXTENDED | 0x53, # 49: Insert, Home, Page Up, Delete
    EXTENDED | 0x4F, EXTENDED | 0x51, # 4d: End, Page Down
    EXTENDED | 0x4D, EXTENDED | 0x4B, EXTENDED | 0x50, EXTENDED | 0x48, # 4f: right, left, down, up
    0x45, EXTENDED | 0x35, 0x37, 0x4A, 0x4E, EXTENDED | 0x1C, # 53: Num Lock, keypad / * - + Enter
    0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49, 0x52, 0x53, # 59: keypad 1 to 9, 0, .
    0x56, EXTENDED | 0x5D # 64: the key left of Z on European keyboards, Menu
  ].freeze

  attr_reader :pipe

  def initialize(pipe)
    @pipe = pipe
    @modifiers = 0
    @held = []
    @repeating = 0 # the usage of the key that repeats, 0 for none
    @repeat_at = 0
  end

  # boot reports, and only when something changes
  def set_up
    number = @pipe.interface.number
    @pipe.device.control_done?(CLASS_REQUEST, SET_PROTOCOL, BOOT_PROTOCOL, number, 0)
    @pipe.device.control_done?(CLASS_REQUEST, SET_IDLE, 0, number, 0)
    @pipe.ask
  end

  # the scancodes for a report, appended to out; an empty report (the
  # transfer failed, the keyboard may be gone) stops the repeat
  def report(bytes, out)
    @repeating = 0 if bytes.empty?
    return if bytes.size < 3 || bytes[2] == TOO_MANY_KEYS

    keys = bytes[2, 6].reject { |usage| usage == 0 }
    modifier_changes(bytes[0], out)
    @held.each { |usage| send_key(usage, RELEASED, out) unless keys.include?(usage) }
    keys.each { |usage| press(usage, out) unless @held.include?(usage) }
    @held = keys
    @repeating = 0 unless @held.include?(@repeating)
  end

  # the newest key held down long enough types again
  def repeat(out)
    return if @repeating == 0 || HW.hw_ticks < @repeat_at

    send_key(@repeating, 0, out)
    @repeat_at = HW.hw_ticks + REPEAT_EVERY
  end

  private

  def press(usage, out)
    send_key(usage, 0, out)
    @repeating = usage
    @repeat_at = HW.hw_ticks + REPEAT_DELAY
  end

  def modifier_changes(modifiers, out)
    bit = 0
    while bit < MODIFIERS.size
      was = (@modifiers >> bit) & 1
      now = (modifiers >> bit) & 1
      scancode(MODIFIERS[bit], now == 1 ? 0 : RELEASED, out) if was != now
      bit += 1
    end
    @modifiers = modifiers
  end

  def send_key(usage, release, out)
    code = usage < SCANCODES.size ? SCANCODES[usage] : 0
    scancode(code, release, out) if code != 0
  end

  def scancode(code, release, out)
    out << 0xE0 if code & EXTENDED != 0
    out << ((code & 0x7F) | release)
  end
end

# A boot mouse: buttons, then x and y movement as signed bytes, and on most
# mice the wheel as a fourth.
class UsbMouse
  attr_reader :pipe

  def initialize(pipe)
    @pipe = pipe
  end

  def set_up
    number = @pipe.interface.number
    @pipe.device.control_done?(UsbKeyboard::CLASS_REQUEST, UsbKeyboard::SET_PROTOCOL, UsbKeyboard::BOOT_PROTOCOL,
                               number, 0)
    @pipe.ask
  end

  # [dx, dy, buttons, wheel] for a report, appended to out; y grows
  # downwards, the wheel turned away from the user is -1, as Mouse counts
  def report(bytes, out)
    return if bytes.size < 3

    wheel = bytes.size >= 4 ? -signed(bytes[3]) : 0
    out << [signed(bytes[1]), signed(bytes[2]), bytes[0] & 7, wheel]
  end

  private

  def signed(byte) = byte >= 0x80 ? byte - 0x100 : byte
end
