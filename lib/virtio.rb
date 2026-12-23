# Virtio-mmio block and network devices, backed by arch/aarch64/kernel.c.
# Only compiled for the AArch64 target (the guard is folded away by Spinel
# before require resolution on x86_64 and wasm builds).
if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && !(defined?(LINUX_AARCH64) && LINUX_AARCH64)
  module VirtIO
    ffi_func :hw_blk_present, [], :long
    ffi_func :hw_blk_sectors, [], :long
    ffi_func :hw_blk_read, [:long, :long, :long], :long
    ffi_func :hw_blk_write, [:long, :long, :long], :long
    ffi_func :hw_blk_flush, [], :long
    ffi_func :hw_net_present, [], :long
    ffi_func :hw_net_mac, [:long], :long
    ffi_func :hw_net_tx, [:long, :long], :long
    ffi_func :hw_net_rx, [:long, :long], :long
  end

  # A virtio-blk disk exposed through the same DMA buffer interface as the
  # AHCI and NVMe disks.
  class VirtioBlk < DmaDisk
    def initialize
      super
      @blocks = VirtIO.hw_blk_present == 0 ? 0 : VirtIO.hw_blk_sectors
      @block_bytes = SECTOR_BYTES
      @blocks_per_command = BUFFER_BYTES / SECTOR_BYTES
      @model = 'virtio-mmio'
      @buffer = HW.hw_dma(BUFFER_BYTES) if @blocks > 0
    end

    def name = 'virtio-blk'

    private

    def transferred?(block, count, writing)
      if writing
        VirtIO.hw_blk_write(block, count, @buffer) != 0
      else
        VirtIO.hw_blk_read(block, count, @buffer) != 0
      end
    end

    def cache_flushed? = VirtIO.hw_blk_flush != 0
  end

  # A virtio-net card; frames go straight through its TX/RX queues.
  class VirtioNet < NetworkCard
    BUFFER_BYTES = 2048

    def initialize
      super
      @present = VirtIO.hw_net_present != 0
      return unless @present

      @mac = Array.new(6) { |index| VirtIO.hw_net_mac(index) & 0xFF }
      @transmit_buffer = HW.hw_dma(BUFFER_BYTES)
      @receive_buffer = HW.hw_dma(BUFFER_BYTES)
    end

    def name = 'virtio-net'
    def present? = @present

    def receive
      return [] unless @present

      length = VirtIO.hw_net_rx(@receive_buffer, BUFFER_BYTES)
      return [] if length <= 0

      frame_at(@receive_buffer, length)
    end

    def transmit(frame)
      return if !@present || frame.size > LONGEST_FRAME

      length = store_frame(@transmit_buffer, frame)
      VirtIO.hw_net_tx(@transmit_buffer, length)
    end
  end
end
