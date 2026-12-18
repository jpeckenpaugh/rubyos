# A mailbox in video memory, after the visible screen, for a host that can
# read and write the emulated machine's video memory: the browser page around
# QEMU (web/). The page finds the screen by the marker, shows boot progress by
# the stage, and writes keyboard and mouse events into a ring that the window
# manager polls. This bypasses QEMU's devices, which are slow to pass input on
# when QEMU itself runs in WebAssembly.
#
# Layout, in 32-bit words from the end of the screen:
#   0 SIGNATURE   1 its complement   2 width   3 height   4 stage
#   5 events written (by the host)   6 events read (by us)
#   7 texts copied (by us)   8 the newest one's length in bytes
#   9 urls asked to open (by us)   10 the newest url's length in bytes
#   16.. the ring: SLOTS events of two words, then COPIED_BYTES bytes for
#   the text an app copied, which the host puts into its own clipboard, then
#   OPEN_BYTES bytes for a URL an app asked the host page to open in a new tab
# A key event is KEY << 24 | scancode (set 1), then 0. A mouse event is
# MOUSE << 24 | buttons << 16 | (wheel + 128) << 8 | clicks, then x << 16 | y;
# clicks is the host's count for a press (2: double click), 0 otherwise.
# A clipboard event is CLIPBOARD << 24 | count << 16 | two bytes, then four
# more: count bytes of text for the clipboard (lib/clipboard.rb), first byte
# highest. A count of 0 empties the clipboard, so a text arrives as one empty
# event and then its bytes, six at a time.
# An address event is ADDRESS << 24 and then the same: the address of the page
# around us, which may hold a program or name an app (apps/share_link.rb). It
# arrives like a clipboard text and ends with an event whose count is 0xFF.
class HostLink
  SIGNATURE = 0x52624F53
  SLOTS = 256
  RING = 16 * 4
  COPIED_TEXT = RING + (SLOTS * 8)
  COPIED_BYTES = 16 * 1024
  OPEN_REQUESTS = 9
  OPEN_LENGTH = 10
  OPEN_TEXT = COPIED_TEXT + COPIED_BYTES
  OPEN_BYTES = 1024
  SIZE = OPEN_TEXT + OPEN_BYTES
  BOOTING = 1
  DESKTOP_UP = 2
  KEY = 1
  MOUSE = 2
  CLIPBOARD = 3
  ADDRESS = 4

  def initialize(lfb, width, height)
    @base = lfb + (width * height * 4)
    @copies_told = 0
    @opens_told = 0
    [SIGNATURE, SIGNATURE ^ 0xFFFFFFFF, width, height, BOOTING, 0, 0].each_with_index do |value, index|
      HW.hw_poke32(@base + (index * 4), value)
    end
    HW.hw_poke32(@base + (OPEN_REQUESTS * 4), 0)
    HW.hw_poke32(@base + (OPEN_LENGTH * 4), 0)
  end

  # true when url is a plain http/https address that fits in OPEN_BYTES
  def self.valid_open_url?(url)
    return false if url.empty? || url.bytesize > OPEN_BYTES
    return false unless url.start_with?('http://') || url.start_with?('https://')

    index = 0
    while index < url.bytesize
      byte = url.getbyte(index)
      return false unless byte.between?(0x21, 0x7E)

      index += 1
    end
    true
  end

  # Asks the host page (web/desktop.js) to open url in a new tab. Writes the
  # text, then its length, then bumps the request count the page watches last.
  def open_url?(url)
    return false unless HostLink.valid_open_url?(url)

    length = url.bytesize
    index = 0
    while index < length
      HW.hw_poke8(@base + OPEN_TEXT + index, url.getbyte(index))
      index += 1
    end
    HW.hw_poke32(@base + (OPEN_LENGTH * 4), length)
    @opens_told += 1
    HW.hw_poke32(@base + (OPEN_REQUESTS * 4), @opens_told & 0xFFFFFFFF)
    true
  end

  def stage=(value)
    HW.hw_poke32(@base + 16, value)
  end

  # hands the events the host wrote since the last poll to the drivers
  def poll(keyboard, mouse)
    tell_copied_text
    written = HW.hw_peek32(@base + 20)
    read = HW.hw_peek32(@base + 24)
    return if read == written

    while read != written
      slot = @base + RING + ((read % SLOTS) * 8)
      deliver(HW.hw_peek32(slot), HW.hw_peek32(slot + 4), keyboard, mouse)
      read = (read + 1) & 0xFFFFFFFF
    end
    HW.hw_poke32(@base + 24, read)
  end

  def deliver(head, data, keyboard, mouse)
    case head >> 24
    when KEY then keyboard.feed(head & 0xFF)
    when MOUSE
      mouse.move_to(data >> 16, data & 0xFFFF, (head >> 16) & 7, ((head >> 8) & 0xFF) - 128, head & 0xFF)
    when CLIPBOARD then receive_clipboard((head >> 16) & 0xFF, ((head & 0xFFFF) << 32) | data)
    when ADDRESS then ShareLink.receive((head >> 16) & 0xFF, ((head & 0xFFFF) << 32) | data)
    end
  end

  # count bytes of the host's clipboard, the first in the highest of the six bytes
  def receive_clipboard(count, six_bytes)
    return Clipboard.take_from_host(+'') if count == 0

    count.times do |index|
      Clipboard.text << ((six_bytes >> (40 - (index * 8))) & 0xFF).chr
    end
  end

  # What an app copied since the last look, for the host's clipboard: the
  # text first, then its length, then the count the host watches.
  def tell_copied_text
    return if Clipboard.copies == @copies_told

    @copies_told = Clipboard.copies
    text = Clipboard.text
    length = [text.bytesize, COPIED_BYTES].min
    length.times { |index| HW.hw_poke8(@base + COPIED_TEXT + index, text.getbyte(index)) }
    HW.hw_poke32(@base + 32, length)
    HW.hw_poke32(@base + 28, @copies_told & 0xFFFFFFFF)
  end
end
