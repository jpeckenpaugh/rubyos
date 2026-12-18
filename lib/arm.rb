# A tiny pure-Ruby ARM 32-bit CPU emulator for RubyOS. It loads a static
# little-endian ARM ELF executable from RubyOS.files, maps its PT_LOAD
# segments into a flat memory image and runs ARM state instructions until a
# Linux ARM EABI exit syscall:
#
#   cpu = Arm.load('hello.elf')
#   cpu.run    # => "Hello from ARM on RubyOS!\n"
#   cpu.output # the bytes written by the emulated program
#
# The emulator keeps explicit general registers R0-R15 (with PC in R15), CPSR
# condition flags, a flat memory byte image and an output buffer. Loaded
# instances are independent. It currently executes ARM state only; Thumb,
# floating point, coprocessors and privileged modes are rejected clearly.

class Arm
  class Error < StandardError; end

  ELF_MAGIC = "\x7FELF".freeze
  ELFCLASS32 = 1
  ELFDATA2LSB = 1
  ET_EXEC = 2
  EM_ARM = 40
  PT_LOAD = 1
  PAGE_BYTES = 4096
  USER_MODE = 0x10

  MASK = 0xFFFF_FFFF
  SIGN = 0x8000_0000
  MOD = 0x1_0000_0000

  N_BIT = 0x8000_0000
  Z_BIT = 0x4000_0000
  C_BIT = 0x2000_0000
  V_BIT = 0x1000_0000
  FLAGS_MASK = 0xF000_0000

  BYTE_MASK = 0xFF

  attr_reader :cpsr, :output, :exit_code, :halted, :instructions, :entry, :memory_size

  # Reads an ARM ELF executable from a RubyOS file (hello.elf is a default file).
  def self.load(name)
    raise Error, "no file named #{name}" unless RubyOS.files.exist?(name)

    new(RubyOS.files.read(name))
  end

  def initialize(bytes)
    raise Error, 'ARM executable must be a String' unless bytes.is_a?(String)

    parse_elf(bytes)
    reset
  end

  # keeps irb from dumping the whole memory image after an assignment
  def inspect
    "#<Arm entry=0x#{format('%08X', @entry)} pc=0x#{format('%08X', pc)} " \
      "memory=#{@memory_size} halted=#{@halted}>"
  end

  # Current program counter (R15).
  def pc = @regs[15]

  # A copy of the general registers, R0-R15.
  def regs
    @regs.map { |value| unsigned(value) }
  end

  def reg(index)
    check_register(index)
    unsigned(@regs[index])
  end

  def set_reg(index, value)
    check_register(index)
    raise Error, 'register value must be an Integer' unless value.is_a?(Integer)

    @regs[index] = wrap(value)
  end

  def halted? = @halted

  # Restores the loaded image, zeroes registers (PC = entry), clears output.
  def reset
    @regs = Array.new(16, 0)
    @regs[15] = @entry
    @cpsr = USER_MODE
    @output = +''
    @exit_code = 0
    @halted = false
    @instructions = 0
    @memory = "\0" * @memory_size
    load_segments
    self
  end

  # Executes one ARM instruction at the current PC.
  def step
    raise Error, 'cpu is halted' if @halted

    address = @regs[15]
    raise Error, format('unaligned program counter 0x%08X', address) if (address & 3) != 0

    @current_pc = address
    @next_pc = nil
    instruction = read_word(address)
    @instructions += 1
    execute(instruction)
    @regs[15] = @next_pc.nil? ? wrap(address + 4) : wrap(@next_pc)
    self
  end

  # Runs until an exit syscall or the step limit, then returns the output text.
  def run(max_steps = 1_000_000)
    raise Error, 'max_steps must be a positive Integer' unless max_steps.is_a?(Integer) && max_steps > 0

    steps = 0
    until @halted
      raise Error, "step limit exceeded (#{max_steps})" if steps >= max_steps

      step
      steps += 1
    end
    @output
  end

  # Reads bytes from the flat memory image for inspection or tests.
  def read_memory(address, length)
    check_memory_range(address, length)
    text = +''
    index = 0
    while index < length
      text << @memory.getbyte(address + index).chr
      index += 1
    end
    text
  end

  # Writes bytes into the flat memory image for inspection or tests.
  def write_memory(address, bytes)
    raise Error, 'memory write must be a String' unless bytes.is_a?(String)

    check_memory_range(address, bytes.bytesize)
    index = 0
    while index < bytes.bytesize
      @memory.setbyte(address + index, bytes.getbyte(index))
      index += 1
    end
  end

  private

  def parse_elf(bytes)
    raise Error, 'ARM executable is too small' if bytes.bytesize < 52
    raise Error, 'not an ELF executable' unless bytes.byteslice(0, 4) == ELF_MAGIC
    raise Error, 'only 32-bit ELF is supported' unless bytes.getbyte(4) == ELFCLASS32
    raise Error, 'only little-endian ELF is supported' unless bytes.getbyte(5) == ELFDATA2LSB
    raise Error, 'only ELF version 1 is supported' unless bytes.getbyte(6) == 1
    raise Error, 'only executable ELF files are supported' unless u16(bytes, 16) == ET_EXEC
    raise Error, 'not an ARM ELF executable' unless u16(bytes, 18) == EM_ARM

    @entry = u32(bytes, 24)
    ph_offset = u32(bytes, 28)
    ph_entry_size = u16(bytes, 42)
    ph_count = u16(bytes, 44)
    raise Error, 'ELF has no program headers' if ph_count == 0
    raise Error, 'unsupported ELF program header size' if ph_entry_size < 32
    raise Error, 'program header table is outside the file' if ph_offset + (ph_count * ph_entry_size) > bytes.bytesize

    @segment_addresses = []
    @segment_memories = []
    max_end = 0
    ph_count.times do |index|
      offset = ph_offset + (index * ph_entry_size)
      raise Error, 'program header out of bounds' if offset < 0 || offset + 32 > bytes.bytesize

      max_end = parse_program_header(bytes, offset, max_end)
    end
    raise Error, 'ELF has no loadable segments' if @segment_addresses.empty?

    @memory_size = ((max_end + PAGE_BYTES - 1) / PAGE_BYTES) * PAGE_BYTES
    raise Error, 'entry point is outside loaded memory' if @entry < 0 || @entry >= @memory_size
  end

  def parse_program_header(bytes, offset, max_end)
    return max_end unless u32(bytes, offset) == PT_LOAD

    file_offset = u32(bytes, offset + 4)
    vaddr = u32(bytes, offset + 8)
    file_size = u32(bytes, offset + 16)
    memory_size = u32(bytes, offset + 20)
    raise Error, 'loadable segment has invalid sizes' if file_size > memory_size
    raise Error, 'loadable segment is outside the file' if file_offset + file_size > bytes.bytesize
    raise Error, 'loadable segment wraps the address space' if vaddr + memory_size > MOD

    memory = "\0" * memory_size
    index = 0
    while index < file_size
      memory.setbyte(index, bytes.getbyte(file_offset + index))
      index += 1
    end
    @segment_addresses << vaddr
    @segment_memories << memory
    vaddr + memory_size > max_end ? vaddr + memory_size : max_end
  end

  def load_segments
    @segment_addresses.each_with_index do |address, index|
      memory = @segment_memories[index]
      index2 = 0
      while index2 < memory.bytesize
        @memory.setbyte(address + index2, memory.getbyte(index2))
        index2 += 1
      end
    end
  end

  def u16(bytes, offset)
    bytes.getbyte(offset) | (bytes.getbyte(offset + 1) << 8)
  end

  def u32(bytes, offset)
    bytes.getbyte(offset) | (bytes.getbyte(offset + 1) << 8) |
      (bytes.getbyte(offset + 2) << 16) | (bytes.getbyte(offset + 3) << 24)
  end

  def check_register(index)
    raise Error, "register #{index} out of range" unless index.is_a?(Integer) && index >= 0 && index < 16
  end

  def check_memory_range(address, length)
    raise Error, 'memory length must be a non-negative Integer' unless length.is_a?(Integer) && length >= 0
    raise Error, 'memory address must be an Integer' unless address.is_a?(Integer)
    raise Error, format('invalid memory address 0x%X', address) if address < 0 || address >= MOD
    raise Error, format('memory access out of bounds at 0x%08X', address) if address + length > @memory_size
  end

  def read_byte(address)
    check_memory_range(address, 1)
    @memory.getbyte(address)
  end

  def read_word(address)
    check_memory_range(address, 4)
    @memory.getbyte(address) | (@memory.getbyte(address + 1) << 8) |
      (@memory.getbyte(address + 2) << 16) | (@memory.getbyte(address + 3) << 24)
  end

  def write_byte(address, value)
    check_memory_range(address, 1)
    @memory.setbyte(address, value & BYTE_MASK)
  end

  def write_word(address, value)
    check_memory_range(address, 4)
    bits = value & MASK
    index = 0
    while index < 4
      @memory.setbyte(address + index, (bits >> (index * 8)) & BYTE_MASK)
      index += 1
    end
  end

  def wrap(value)
    bits = value & MASK
    bits >= SIGN ? bits - MOD : bits
  end

  def unsigned(value)
    value & MASK
  end
end

require_relative 'arm_run'
