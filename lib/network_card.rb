# What the network stack needs from a network card, and what the drivers
# share. A frame is an Array of bytes (Integers 0..255), from the destination
# address to the end of the data; the card adds and removes the checksum.
class NetworkCard
  SHORTEST_FRAME = 60
  LONGEST_FRAME = 1514

  # the card's address, six bytes
  attr_reader :mac

  def initialize
    @mac = [0, 0, 0, 0, 0, 0]
  end

  def name = 'none'
  def present? = false

  # the next frame that arrived, or an empty Array
  def receive = []

  def transmit(_frame); end

  # the first card a driver here knows: QEMU's default for RubyOS, then
  # Intel's (VirtualBox's, QEMU's others, most Intel PCs'), then the Realtek
  # of most desktop boards
  def self.find
    if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && defined?(LINUX_AARCH64) && LINUX_AARCH64
      return nil # Linux userspace target: no emulated network card yet
    end
    if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && !(defined?(LINUX_AARCH64) && LINUX_AARCH64)
      virtio = VirtioNet.new
      return virtio if virtio.present?
    end
    realtek = Rtl8139.new
    return realtek if realtek.present?

    intel = E1000.new
    return intel if intel.present?

    Rtl8169.new
  end

  # the bytes in memory at address, as a frame
  def frame_at(address, length)
    frame = Array.new(length, 0)
    index = 0
    while index < length
      frame[index] = HW.hw_peek8(address + index)
      index += 1
    end
    frame
  end

  # Copies the frame to memory at address, padded with zeros to the shortest
  # frame Ethernet allows. Returns the number of bytes written.
  def store_frame(address, frame)
    length = [frame.size, SHORTEST_FRAME].max
    index = 0
    while index < length
      HW.hw_poke8(address + index, index < frame.size ? frame[index] : 0)
      index += 1
    end
    length
  end
end
