# Pages of DMA memory for USB devices: contexts, rings, report buffers.
# hw_dma's 16 MB cannot be given back, and a keyboard behind a KVM switch is
# unplugged and plugged in again each time the switch turns; so the pages of
# a device that went away are kept here for the next one.
module UsbMemory
  PAGE = 4096
  @free = []

  # a zeroed page, or 0 when the DMA memory has run out
  def self.page
    return HW.hw_dma(PAGE) if @free.empty?

    address = @free.pop
    offset = 0
    while offset < PAGE
      HW.hw_poke64(address + offset, 0)
      offset += 8
    end
    address
  end

  def self.give_back(address)
    @free << address if address != 0
  end
end
