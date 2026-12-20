# An NVMe SSD (PCI class 01:08:02), the disk of most PCs made since about
# 2018, and QEMU's -device nvme. Polled: no interrupt.
#
# The controller's registers are in memory (base address register 0, 64-bit).
# Commands go into a submission queue in memory, 64 bytes each; the driver
# then writes the queue's new tail to the queue's doorbell register. The
# controller answers in a completion queue, 16 bytes each, whose phase bit
# flips every time round the queue, so the driver knows a new answer when
# the bit is the one it expects. Queue 0 is the admin queue (identify, make
# queues); the driver makes one more pair, queue 1, for reading and writing.
#
# RubyOS uses the first namespace (the controller's first disk).
class NvmeDisk < DmaDisk
  CLASS_CODE = 0x010802 # mass storage, non-volatile memory, NVMe
  REGISTER_BYTES = 0x2000

  # registers
  CAPABILITIES = 0x00 # 64 bits
  INTERRUPT_MASK_SET = 0x0C
  CONFIGURATION = 0x14
  STATUS = 0x1C
  ADMIN_QUEUE_SIZES = 0x24
  ADMIN_SUBMISSION_QUEUE = 0x28 # 64 bits
  ADMIN_COMPLETION_QUEUE = 0x30 # 64 bits
  DOORBELLS = 0x1000

  ENABLE = 1
  READY = 1 # in STATUS
  FATAL = 2 # in STATUS
  # in CONFIGURATION: NVM command set, 4 KB pages, 64-byte submissions, 16-byte completions
  QUEUE_ENTRY_SIZES = (6 << 16) | (4 << 20)

  PAGE_BYTES = 4096
  QUEUE_ENTRIES = 16
  SUBMISSION_BYTES = 64
  COMPLETION_BYTES = 16
  ADMIN = 0
  IO = 1

  # admin commands
  CREATE_SUBMISSION_QUEUE = 0x01
  CREATE_COMPLETION_QUEUE = 0x05
  IDENTIFY = 0x06
  IDENTIFY_NAMESPACE = 0
  IDENTIFY_CONTROLLER = 1
  ACTIVE_NAMESPACES = 2
  QUEUE_PHYSICALLY_CONTIGUOUS = 1

  # NVM commands
  FLUSH = 0x00
  WRITE = 0x01
  READ = 0x02

  # in the controller's identity
  MODEL_AT = 24
  MODEL_BYTES = 40
  MAX_TRANSFER_AT = 77 # as a power of two of pages; 0: no limit
  # in a namespace's identity
  NAMESPACE_SIZE_AT = 0 # in blocks, 64 bits
  FORMATTED_SIZE_AT = 26 # which of the formats below is in use
  INLINE_METADATA = 0x10
  FORMATS_AT = 128 # 4 bytes each: metadata bytes, then the block size as a power of two

  def initialize(location)
    super()
    @location = location
    @registers = 0
    @doorbell_stride = 4
    @timeout = TIMEOUT_TICKS
    @namespace = 1
    @queues = [0, 0] # per queue: its submission queue's memory
    @completions = [0, 0] # and its completion queue's
    @tails = [0, 0]
    @heads = [0, 0]
    @phases = [1, 1]
    @command_id = 0
    @identity = 0 # a page for the identify answers
    @page_list = 0 # the buffer's pages after the first, for a command over more than two
    @max_transfer_bytes = BUFFER_BYTES
    @pending_blocks = 0 # the namespace's size, until its queues are made
    set_up
  end

  def name = "NVMe namespace #{@namespace}"

  private

  # the controller's registers; read and write are the disk's own
  def register(offset) = HW.hw_peek32(@registers + offset)
  def set_register(offset, value) = HW.hw_poke32(@registers + offset, value)

  def register64(offset) = register(offset) | (register(offset + 4) << 32)

  def set_register64(offset, value)
    set_register(offset, value & 0xFFFF_FFFF)
    set_register(offset + 4, value >> 32)
  end

  # Resets the controller, gives it the admin queues, identifies it and its
  # first namespace and makes the I/O queues. Leaves @blocks at 0 when any
  # step fails.
  def set_up
    address = PCI.memory_region(@location, 0)
    return if address == 0

    PCI.enable_polled(@location)
    @registers = HW.hw_map(address, REGISTER_BYTES)
    capabilities = register64(CAPABILITIES)
    return if capabilities & 0xFFFF_FFFF == 0xFFFF_FFFF
    return unless (capabilities >> 48) & 0x0F == 0 && allocated? # pages of 4 KB are allowed

    @doorbell_stride = 4 << ((capabilities >> 32) & 0x0F)
    # how long the controller may take to get ready, in 500 ms; at most 20 s here
    @timeout = (((capabilities >> 24) & 0xFF) * 50).clamp(50, 2000)
    return unless reset? && enabled?

    controller_identified? && namespace_found? && io_queues_made?
  end

  def allocated?
    @queues = [HW.hw_dma(PAGE_BYTES), HW.hw_dma(PAGE_BYTES)]
    @completions = [HW.hw_dma(PAGE_BYTES), HW.hw_dma(PAGE_BYTES)]
    @identity = HW.hw_dma(PAGE_BYTES)
    @page_list = HW.hw_dma(PAGE_BYTES)
    @buffer = HW.hw_dma(BUFFER_BYTES)
    return false if (@queues + @completions + [@identity, @page_list, @buffer]).include?(0)

    fill_page_list
    true
  end

  # the addresses of the buffer's second, third ... page
  def fill_page_list
    (BUFFER_BYTES / PAGE_BYTES).times do |index|
      address = @buffer + ((index + 1) * PAGE_BYTES)
      HW.hw_poke32(@page_list + (index * 8), address & 0xFFFF_FFFF)
      HW.hw_poke32(@page_list + (index * 8) + 4, address >> 32)
    end
  end

  # a controller the firmware left enabled is stopped first
  def reset?
    set_register(CONFIGURATION, register(CONFIGURATION) & ~ENABLE & 0xFFFF_FFFF)
    Poll.reached?(@registers + STATUS, READY, 0, @timeout)
  end

  def enabled?
    set_register(INTERRUPT_MASK_SET, 0xFFFF_FFFF)
    set_register(ADMIN_QUEUE_SIZES, ((QUEUE_ENTRIES - 1) << 16) | (QUEUE_ENTRIES - 1))
    set_register64(ADMIN_SUBMISSION_QUEUE, @queues[ADMIN])
    set_register64(ADMIN_COMPLETION_QUEUE, @completions[ADMIN])
    set_register(CONFIGURATION, QUEUE_ENTRY_SIZES | ENABLE)
    Poll.reached?(@registers + STATUS, READY | FATAL, READY, @timeout)
  end

  def controller_identified?
    return false unless admin_succeeded?(IDENTIFY, 0, @identity, IDENTIFY_CONTROLLER, 0)

    @model = text_at(@identity + MODEL_AT, MODEL_BYTES, false)
    limit = HW.hw_peek8(@identity + MAX_TRANSFER_AT)
    @max_transfer_bytes = limit == 0 || limit > 4 ? BUFFER_BYTES : [PAGE_BYTES << limit, BUFFER_BYTES].min
    true
  end

  # the first active namespace: its size and block size
  def namespace_found?
    if admin_succeeded?(IDENTIFY, 0, @identity, ACTIVE_NAMESPACES, 0) && HW.hw_peek32(@identity) != 0
      @namespace = HW.hw_peek32(@identity)
    end
    return false unless admin_succeeded?(IDENTIFY, @namespace, @identity, IDENTIFY_NAMESPACE, 0)

    formatted = HW.hw_peek8(@identity + FORMATTED_SIZE_AT)
    format_at = @identity + FORMATS_AT + ((formatted & 0x0F) * 4)
    block_shift = HW.hw_peek8(format_at + 2)
    # metadata within the blocks, or blocks of a size RubyOS does not handle: left alone
    return false if formatted & INLINE_METADATA != 0 && HW.hw_peek16(format_at) != 0
    return false unless block_shift.between?(9, 12)

    @block_bytes = 1 << block_shift
    @blocks_per_command = @max_transfer_bytes / @block_bytes
    @pending_blocks = HW.hw_peek32(@identity + NAMESPACE_SIZE_AT) | (HW.hw_peek32(@identity + 4) << 32)
    @pending_blocks > 0
  end

  # the I/O queue pair; only then does the disk count as present
  def io_queues_made?
    sizes = ((QUEUE_ENTRIES - 1) << 16) | IO
    contiguous = QUEUE_PHYSICALLY_CONTIGUOUS
    return false unless admin_succeeded?(CREATE_COMPLETION_QUEUE, 0, @completions[IO], sizes, contiguous)
    # the submission queue answers in the completion queue of the same number
    return false unless admin_succeeded?(CREATE_SUBMISSION_QUEUE, 0, @queues[IO], sizes, (IO << 16) | contiguous)

    @blocks = @pending_blocks
    true
  end

  def admin_succeeded?(opcode, namespace, address, dword10, dword11)
    succeeded?(ADMIN, opcode, namespace, address, 0, [dword10, dword11, 0])
  end

  def transferred?(block, count, writing)
    second = if count * @block_bytes <= PAGE_BYTES then 0
             elsif count * @block_bytes <= 2 * PAGE_BYTES then @buffer + PAGE_BYTES
             else @page_list
             end
    dwords = [block & 0xFFFF_FFFF, block >> 32, count - 1]
    succeeded?(IO, writing ? WRITE : READ, @namespace, @buffer, second, dwords)
  end

  def cache_flushed? = succeeded?(IO, FLUSH, @namespace, 0, 0, [0, 0, 0])

  # Puts a command in the queue, rings its doorbell and polls for the
  # answer. True when the controller reports success.
  def succeeded?(queue, opcode, namespace, first_page, second_page, dwords)
    @command_id = (@command_id + 1) & 0xFFFF
    entry = @queues[queue] + (@tails[queue] * SUBMISSION_BYTES)
    16.times { |index| HW.hw_poke32(entry + (index * 4), 0) }
    HW.hw_poke32(entry, opcode | (@command_id << 16))
    HW.hw_poke32(entry + 4, namespace)
    HW.hw_poke32(entry + 24, first_page & 0xFFFF_FFFF)
    HW.hw_poke32(entry + 28, first_page >> 32)
    HW.hw_poke32(entry + 32, second_page & 0xFFFF_FFFF)
    HW.hw_poke32(entry + 36, second_page >> 32)
    dwords.size.times { |index| HW.hw_poke32(entry + 40 + (index * 4), dwords[index]) }
    @tails[queue] = (@tails[queue] + 1) % QUEUE_ENTRIES
    set_register(doorbell(queue, false), @tails[queue])
    answered?(queue)
  end

  def doorbell(queue, completion) = DOORBELLS + (((2 * queue) + (completion ? 1 : 0)) * @doorbell_stride)

  # waits for the next completion of the queue, takes it off the queue and
  # answers whether its status is success
  def answered?(queue)
    entry = @completions[queue] + (@heads[queue] * COMPLETION_BYTES)
    # the phase bit is bit 16 of the entry's last double word
    return false unless Poll.reached?(entry + 12, 1 << 16, @phases[queue] << 16, [@timeout, TIMEOUT_TICKS].max)

    status = (HW.hw_peek32(entry + 12) >> 17) & 0x7FFF
    @heads[queue] = (@heads[queue] + 1) % QUEUE_ENTRIES
    @phases[queue] ^= 1 if @heads[queue] == 0
    set_register(doorbell(queue, true), @heads[queue])
    status == 0
  end
end
