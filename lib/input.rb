# Keyboard and mouse: PS/2, decoded in Ruby. The C side only queues the bytes.

# One key press. name: "a", "enter", "f5", "up" ...; char: the text it types ("" for none)
class KeyEvent
  attr_reader :name, :char, :shift, :ctrl, :alt

  def initialize(name, char, shift, ctrl, alt)
    @name = name
    @char = char
    @shift = shift
    @ctrl = ctrl
    @alt = alt
  end
end

# kind: "down", "up", "move" (no button), "drag" (a button held), "wheel"
# x, y: in the receiver's coordinates; button: 1 left, 2 right, 3 middle
# wheel: -1 up (away from the user), 1 down
# A "move" to (-1, -1) says that the pointer left the receiver.
class MouseEvent
  attr_reader :kind, :x, :y, :button, :wheel, :clicks

  def initialize(kind, x, y, button, wheel, clicks = 1)
    @kind = kind
    @x = x
    @y = y
    @button = button
    @wheel = wheel
    @clicks = clicks
  end

  def at(x, y) = MouseEvent.new(@kind, x, y, @button, @wheel, @clicks)
end

# scancode set 1, US layout
class Keyboard
  PLAIN = "\0\e1234567890-=\b\tqwertyuiop[]\n\0asdfghjkl;'`\0\\zxcvbnm,./\0*\0 ".freeze
  SHIFT = "\0\e!@\#$%^&*()_+\b\tQWERTYUIOP{}\n\0ASDFGHJKL:\"~\0|ZXCVBNM<>?\0*\0 ".freeze
  EXTENDED = { 0x48 => 'up', 0x50 => 'down', 0x4B => 'left', 0x4D => 'right', 0x47 => 'home', 0x4F => 'end',
               0x49 => 'pgup', 0x51 => 'pgdn', 0x53 => 'delete', 0x52 => 'insert', 0x1C => 'enter', 0x35 => '/',
               0x5B => 'super', 0x5C => 'super' }.freeze # the keys with the logo, left and right
  FKEYS = { 0x3B => 'f1', 0x3C => 'f2', 0x3D => 'f3', 0x3E => 'f4', 0x3F => 'f5', 0x40 => 'f6',
            0x41 => 'f7', 0x42 => 'f8', 0x43 => 'f9', 0x44 => 'f10', 0x57 => 'f11', 0x58 => 'f12' }.freeze

  def initialize
    @plain = PLAIN.bytes
    @shifted = SHIFT.bytes
    @shift = false
    @ctrl = false
    @alt = false
    @caps = false
    @ext = false
    @fed = []
    @waiting = []
  end

  # true while an Alt key is down (the window switcher stays up that long)
  def alt_held? = @alt

  # a scancode from elsewhere than the PS/2 port (see HostLink)
  def feed(code)
    @fed << code
  end

  # the key presses since the last poll
  def poll
    decode_pending
    out = @waiting
    @waiting = []
    out
  end

  # Was Ctrl+C pressed since the last poll? Takes that key press; the others
  # wait for the next poll. For a running program that nobody else can stop.
  def interrupt_pressed?
    decode_pending
    at = 0
    at += 1 while at < @waiting.size && !interrupt_key?(@waiting[at])
    return false if at == @waiting.size

    @waiting.delete_at(at)
    true
  end

  def interrupt_key?(event) = event.ctrl && event.name == 'c'

  def decode_pending
    while (code = HW.hw_key) >= 0
      scancode(code, @waiting)
    end
    @fed.each { |code| scancode(code, @waiting) }
    @fed = []
  end

  # one byte of scancode set 1; a completed key press goes to out
  def scancode(code, out)
    if code == 0xE0
      @ext = true
      return
    end
    ext = @ext
    @ext = false
    release = code >= 0x80
    code &= 0x7F
    case code
    when 0x2A, 0x36 then @shift = !release
    when 0x1D then @ctrl = !release
    when 0x38 then @alt = !release
    else
      return if release

      event = decode(code, ext)
      out << event if event
    end
  end

  def decode(code, ext)
    if ext
      name = EXTENDED[code]
      return nil unless name
      return KeyEvent.new('enter', "\n", @shift, @ctrl, @alt) if name == 'enter'

      return KeyEvent.new(name, '', @shift, @ctrl, @alt)
    end
    if code == 0x3A
      @caps = !@caps
      return nil
    end
    f = FKEYS[code]
    return KeyEvent.new(f, '', @shift, @ctrl, @alt) if f
    return nil if code >= @plain.size

    b = (@shift ? @shifted : @plain)[code]
    return nil if b == 0

    ch = b.chr
    ch = (@shift ? ch.downcase : ch.upcase) if @caps && ch.match?(/[a-zA-Z]/)
    case b
    when 10 then KeyEvent.new('enter', "\n", @shift, @ctrl, @alt)
    when 8 then KeyEvent.new('backspace', '', @shift, @ctrl, @alt)
    when 9 then KeyEvent.new('tab', "\t", @shift, @ctrl, @alt)
    when 27 then KeyEvent.new('esc', '', @shift, @ctrl, @alt)
    when 32 then KeyEvent.new('space', ' ', @shift, @ctrl, @alt)
    else KeyEvent.new(@plain[code].chr, @ctrl || @alt ? '' : ch, @shift, @ctrl, @alt)
    end
  end
end

# a PS/2 mouse with a wheel (IntelliMouse), on IRQ 12
class Mouse
  attr_reader :x, :y, :buttons, :wheel

  def initialize(w, h)
    @w = w
    @h = h
    @x = w / 2
    @y = h / 2
    @buttons = 0
    @wheel = 0
    @packet = []
    @size = 3
    @states = []
  end

  # Keep the pointer inside a resized screen.
  def resize(w, h)
    @w = w
    @h = h
    @x = @x.clamp(0, [w - 1, 0].max)
    @y = @y.clamp(0, [h - 1, 0].max)
  end

  # the [x, y, buttons, clicks] of each packet since the last call: a click shorter
  # than a frame is still a press and a release
  def take_states
    s = @states
    @states = []
    s
  end

  # The i8042 controller's ports, and how long to wait for each answer: a
  # tenth of a second, and at most so many looks should the timer not run.
  STATUS = 0x64
  DATA = 0x60
  WAIT_TICKS = 10
  WAIT_LOOKS = 200_000
  LEFTOVERS = 64 # bytes at most to throw away after setup
  PIC_MASK = 0x21 # the first interrupt controller's mask
  KEYBOARD_IRQ = 2 # its bit for IRQ 1

  # Many new PCs have no PS/2 controller; the empty bus reads 0xFF there.
  def self.controller? = HW.hw_inb(STATUS) != 0xFF

  # waits until the status bit (1: an answer waiting, 2: still busy) is set or
  # clear; false when the time is up
  def status_reached?(bit, set)
    started = HW.hw_ticks
    looks = 0
    while ((HW.hw_inb(STATUS) & bit) != 0) != set
      looks += 1
      return false if looks > WAIT_LOOKS || HW.hw_ticks - started > WAIT_TICKS
    end
    true
  end

  def ready_to_write? = status_reached?(2, false)
  def answer_waiting? = status_reached?(1, true)

  # a byte to the controller (STATUS) or the device (DATA), once it can take one
  def sent?(port, byte)
    return false unless ready_to_write?

    HW.hw_outb(port, byte)
    true
  end

  # the next byte the controller has, or -1 when none comes
  def answer = answer_waiting? ? HW.hw_inb(DATA) : -1

  # a byte for the mouse; true when it answered (its ACK)
  def acknowledged?(byte) = sent?(STATUS, 0xD4) && sent?(DATA, byte) && answer >= 0

  # Before IRQ 12 is unmasked: the answers are read here, not queued. Gives
  # up at the first step that gets no answer, so that a PC without PS/2
  # boots all the same (the keyboard needs no setup: it works as the
  # firmware left it).
  def setup
    unless Mouse.controller?
      Serial.log 'input: no PS/2 controller'
      return
    end
    mask = HW.hw_inb(PIC_MASK)
    HW.hw_outb(PIC_MASK, mask | KEYBOARD_IRQ) # the keyboard's interrupt would take the controller's answers
    Serial.log 'input: no PS/2 mouse' unless mouse_ready?
    throw_away_leftovers
    HW.hw_outb(PIC_MASK, mask)
  end

  def mouse_ready?
    return false unless sent?(STATUS, 0xA8) && sent?(STATUS, 0x20) # the second port on; the configuration?

    config = answer
    return false if config < 0
    return false unless sent?(STATUS, 0x60) && sent?(DATA, (config | 2) & ~0x20) # its interrupt on, its clock on
    return false unless acknowledged?(0xF6)

    [200, 100, 80].each do |rate| # the IntelliMouse knock: a wheel
      return false unless acknowledged?(0xF3) && acknowledged?(rate)
    end
    return false unless acknowledged?(0xF2)

    @size = answer == 3 ? 4 : 3
    acknowledged?(0xF4)
  end

  # nothing of the answers may be left for the interrupt
  def throw_away_leftovers
    count = 0
    while count < LEFTOVERS && (HW.hw_inb(STATUS) & 1) != 0
      HW.hw_inb(DATA)
      count += 1
    end
  end

  ACK = 0xFA

  # Can a packet begin with this byte? Bit 3 of the first byte is always set.
  # An ACK left over from setup has it set too, and read as a first byte it
  # would be a jump of the pointer with the right button down.
  def self.first_byte?(byte) = (byte & 8) != 0 && byte != ACK

  # reads the queued bytes; answers true when something changed
  def poll
    changed = false
    while (b = HW.hw_mouse) >= 0
      next if @packet.empty? && !Mouse.first_byte?(b) # resynchronize

      @packet << b
      next if @packet.size < @size

      flags = @packet[0]
      dx = @packet[1] - ((flags & 0x10) == 0 ? 0 : 256)
      dy = @packet[2] - ((flags & 0x20) == 0 ? 0 : 256)
      if @size == 4
        z = @packet[3] & 0x0F
        @wheel += z >= 8 ? z - 16 : z
      end
      @x = (@x + dx).clamp(0, @w - 1)
      @y = (@y - dy).clamp(0, @h - 1)
      @buttons = flags & 7
      @states << [@x, @y, @buttons, 0]
      @packet = []
      changed = true
    end
    changed
  end

  # an absolute position from elsewhere than the PS/2 port (see HostLink);
  # clicks is the host's count for a press (2: double click), 0 if unknown
  def move_to(x, y, buttons, wheel, clicks)
    @x = x.clamp(0, @w - 1)
    @y = y.clamp(0, @h - 1)
    @buttons = buttons & 7
    @wheel += wheel
    @states << [@x, @y, @buttons, clicks]
  end

  def take_wheel
    w = @wheel
    @wheel = 0
    w
  end
end
