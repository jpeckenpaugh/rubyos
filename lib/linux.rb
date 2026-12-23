# The Linux/AArch64 userspace target's disk: a file on the host (RUBYOS_DISK,
# or disk.img), read and written in 512-byte sectors through arch/linux-aarch64/kernel.c.
# Only compiled when LINUX_AARCH64 is defined; the x86_64, bare-metal AArch64
# and WASM builds never load this file.
if RUBY_PLATFORM.start_with?('aarch64') && defined?(AARCH64) && AARCH64 && defined?(LINUX_AARCH64) && LINUX_AARCH64
  module LinuxHal
    ffi_func :hw_blk_present, [], :long
    ffi_func :hw_blk_sectors, [], :long
    ffi_func :hw_blk_read, [:long, :long, :long], :long
    ffi_func :hw_blk_write, [:long, :long, :long], :long
    ffi_func :hw_blk_flush, [], :long
    ffi_func :hw_resize_pending, [], :long
    ffi_func :hw_resize_apply, [], :long
  end

  # Reopen HW for the Linux-only reset hook (os.rb's RubyOS.reboot).
  module HW
    ffi_func :hw_reboot, [], :void
  end

  # A file-backed disk exposed through the same DMA buffer interface as the
  # AHCI, NVMe and virtio disks.
  class LinuxDisk < DmaDisk
    def initialize
      super
      @blocks = LinuxHal.hw_blk_present == 0 ? 0 : LinuxHal.hw_blk_sectors
      @block_bytes = SECTOR_BYTES
      @blocks_per_command = BUFFER_BYTES / SECTOR_BYTES
      @model = 'Linux file disk'
      @buffer = HW.hw_dma(BUFFER_BYTES) if @blocks > 0
    end

    def name = 'linux disk'

    private

    def transferred?(block, count, writing)
      if writing
        LinuxHal.hw_blk_write(block, count, @buffer) != 0
      else
        LinuxHal.hw_blk_read(block, count, @buffer) != 0
      end
    end

    def cache_flushed? = LinuxHal.hw_blk_flush != 0
  end
end
