# Tests of the little ARM CPU emulator on the host's Ruby:
#   ruby test/arm_test.rb
# hello.elf is built from test/fixtures/hello.S (see its header for the exact
# arm-linux-gnueabi-as and arm-linux-gnueabi-ld commands). The small test
# programs below are assembled by hand from the same ARM instruction encodings
# and wrapped in a minimal ELF32 executable by ArmProgram.
require 'minitest/autorun'

class ArmTestFiles
  def initialize(files)
    @files = files
  end

  def exist?(name) = @files.key?(name)
  def read(name) = @files[name] || ''
end

module RubyOS
  class << self
    attr_accessor :files
  end
end

require_relative '../lib/arm'

# Builds a minimal little-endian ARM ET_EXEC ELF with one PT_LOAD segment.
class ArmProgram
  BASE = 0x10000
  EXIT = [0xE3A00000, 0xE3A07001, 0xEF000000].freeze # mov r0,#0; mov r7,#1; svc 0

  def initialize(words, data: '', bss: 0, base: BASE)
    @words = words
    @data = data.b
    @bss = bss
    @base = base
  end

  def payload
    code = +''
    @words.each { |word| code << [word].pack('V') }
    code << @data
  end

  def bytes
    ident = "\x7FELF".b + [1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0].pack('C*')
    header = ident + [2, 40, 1, @base, 52, 0, 0x05000200, 52, 32, 1, 0, 0, 0].pack('vvVVVVVvvvvvv')
    body = payload
    program = [1, 0x100, @base, @base, body.bytesize, body.bytesize + @bss, 5, 0x1000].pack('VVVVVVVV')
    header + program + ("\0" * (0x100 - header.bytesize - program.bytesize)) + body
  end
end

class ArmTest < Minitest::Test
  FIXTURE = File.binread(File.expand_path('fixtures/hello.elf', __dir__)).freeze
  HELLO = "Hello from ARM on RubyOS!\n".freeze

  def setup
    RubyOS.files = ArmTestFiles.new('hello.elf' => FIXTURE)
  end

  def machine(words, data: '', bss: 0)
    Arm.new(ArmProgram.new(words, data: data, bss: bss).bytes)
  end

  def run_words(words)
    cpu = machine(words + ArmProgram::EXIT)
    cpu.run
    cpu
  end

  def test_loads_hello_fixture_and_initial_state
    cpu = Arm.load('hello.elf')
    assert_equal 0x10000, cpu.entry
    assert_equal 0x11000, cpu.memory_size
    assert_equal 0x10000, cpu.pc
    assert_equal Arm::USER_MODE, cpu.cpsr
    assert_equal '', cpu.output
    assert_equal 0, cpu.exit_code
    assert_equal 0, cpu.instructions
    refute cpu.halted?
    assert_equal 16, cpu.regs.size
    assert_equal 0x10000, cpu.regs[15]
    assert_equal "\x01\x00\xA0\xE3".b, cpu.read_memory(0x10000, 4)
    assert_includes cpu.inspect, 'Arm entry=0x00010000'
  end

  def test_hello_world_steps_instruction_by_instruction
    cpu = Arm.load('hello.elf')
    4.times { cpu.step }
    assert_equal '', cpu.output
    assert_equal 0x10010, cpu.pc
    refute cpu.halted?
    cpu.step
    assert_equal HELLO, cpu.output
    assert_equal 26, cpu.reg(0)
    assert_equal 0x10014, cpu.pc
    refute cpu.halted?
    3.times { cpu.step }
    assert cpu.halted?
    assert_equal 0, cpu.exit_code
    assert_equal 0x10020, cpu.pc
    assert_equal 8, cpu.instructions
  end

  def test_hello_world_run_output_reset_and_isolated_instances
    first = Arm.load('hello.elf')
    second = Arm.load('hello.elf')
    assert_equal HELLO, first.run
    assert first.halted?
    assert_equal 0, first.exit_code
    refute second.halted?
    assert_equal 0, second.instructions
    assert_equal '', second.output
    assert_equal 0x10000, second.pc
    second.write_memory(0x10024, 'J')
    assert_equal "Jello from ARM on RubyOS!\n", second.run
    assert_equal HELLO, first.output
    cpu = Arm.load('hello.elf')
    cpu.run
    expected = cpu.regs
    expected_cpsr = cpu.cpsr
    cpu.write_memory(0x10024, 'X')
    cpu.reset
    assert_equal 0x10000, cpu.pc
    assert_equal '', cpu.output
    assert_equal 0, cpu.instructions
    refute cpu.halted?
    assert_equal "\x48".b, cpu.read_memory(0x10024, 1)
    assert_equal HELLO, cpu.run
    assert_equal expected, cpu.regs
    assert_equal expected_cpsr, cpu.cpsr
  end

  def test_data_processing_arithmetic_flags_and_overflow
    cpu = run_words(
      [
        0xE3A00005, # mov r0, #5
        0xE3A01003, # mov r1, #3
        0xE0402001, # sub r2, r0, r1        => 2
        0xE0603001, # rsb r3, r0, r1        => -2
        0xE0514000, # subs r4, r1, r0       => -2, C=0
        0xE0C05001, # sbc r5, r0, r1        => 5 - 3 - 1 = 1
        0xE0E06001, # rsc r6, r0, r1        => 3 - 5 - 1 = -3
        0xE0908001, # adds r8, r0, r1       => 8, C=0
        0xE0A09001, # adc r9, r0, r1        => 8
        0xE1700001, # cmn r0, r1            => 8, flags clear
        0xE3A0A102, # mov r10, #0x80000000
        0xE09AB00A  # adds r11, r10, r10    => 0, Z=1 C=1 V=1
      ]
    )
    assert_equal 2, cpu.reg(2)
    assert_equal 0xFFFF_FFFE, cpu.reg(3)
    assert_equal 0xFFFF_FFFE, cpu.reg(4)
    assert_equal 1, cpu.reg(5)
    assert_equal 0xFFFF_FFFD, cpu.reg(6)
    assert_equal 8, cpu.reg(8)
    assert_equal 8, cpu.reg(9)
    assert_equal 0x8000_0000, cpu.reg(10)
    assert_equal 0, cpu.reg(11)
    assert_equal Arm::Z_BIT | Arm::C_BIT | Arm::V_BIT | Arm::USER_MODE, cpu.cpsr
  end

  def test_data_processing_logical_operations_and_comparisons
    cpu = run_words(
      [
        0xE3A000F0, # mov r0, #0xF0
        0xE3A0103C, # mov r1, #0x3C
        0xE0002001, # and r2, r0, r1
        0xE1803001, # orr r3, r0, r1
        0xE0204001, # eor r4, r0, r1
        0xE1C05001, # bic r5, r0, r1
        0xE1E06000, # mvn r6, r0
        0xE3A08101, # mov r8, #0x40000000
        0xE1100001, # tst r0, r1
        0xE1300000  # teq r0, r0
      ]
    )
    assert_equal 0x3C, cpu.reg(1)
    assert_equal 0x30, cpu.reg(2)
    assert_equal 0xFC, cpu.reg(3)
    assert_equal 0xCC, cpu.reg(4)
    assert_equal 0xC0, cpu.reg(5)
    assert_equal 0xFFFF_FF0F, cpu.reg(6)
    assert_equal 0x4000_0000, cpu.reg(8)
    assert_equal Arm::Z_BIT | Arm::USER_MODE, cpu.cpsr
  end

  def test_barrel_shifter_immediate_carry_and_rrx
    cpu = machine(
      [
        0xE3A00102, # mov r0, #0x80000000
        0xE3800009, # orr r0, r0, #9
        0xE1A01200, # mov r1, r0, lsl #4
        0xE1B020A0, # movs r2, r0, lsr #1
        0xE1A03240, # mov r3, r0, asr #4
        0xE1B04260, # movs r4, r0, ror #4
        0xE1B05060  # movs r5, r0, ror #0 (RRX)
      ]
    )
    carry = Arm::C_BIT | Arm::USER_MODE
    2.times { cpu.step }
    assert_equal 0x8000_0009, cpu.reg(0)
    cpu.step
    assert_equal 0x90, cpu.reg(1)
    cpu.step
    assert_equal 0x4000_0004, cpu.reg(2)
    assert_equal carry, cpu.cpsr
    cpu.step
    assert_equal 0xF800_0000, cpu.reg(3)
    cpu.step
    assert_equal 0x9800_0000, cpu.reg(4)
    assert_equal Arm::N_BIT | carry, cpu.cpsr
    cpu.step
    assert_equal 0xC000_0004, cpu.reg(5)
    assert_equal Arm::N_BIT | carry, cpu.cpsr
  end

  def test_barrel_shifter_register_and_32_bit_shift_carry
    cpu = machine(
      [
        0xE3A00102, # mov r0, #0x80000000
        0xE3800009, # orr r0, r0, #9
        0xE3A06004, # mov r6, #4
        0xE1A08610, # mov r8, r0, lsl r6
        0xE1B09630, # movs r9, r0, lsr r6
        0xE1A0A650, # mov r10, r0, asr r6
        0xE1A0B670, # mov r11, r0, ror r6
        0xE3A0C020, # mov r12, #32
        0xE1B0DC10, # movs r13, r0, lsl r12
        0xE1B0E200  # movs r14, r0, lsl #4
      ]
    )
    carry = Arm::C_BIT | Arm::USER_MODE
    4.times { cpu.step }
    assert_equal 0x90, cpu.reg(8)
    cpu.step
    assert_equal 0x0800_0000, cpu.reg(9)
    assert_equal carry, cpu.cpsr
    cpu.step
    assert_equal 0xF800_0000, cpu.reg(10)
    cpu.step
    assert_equal 0x9800_0000, cpu.reg(11)
    cpu.step
    cpu.step
    assert_equal 0, cpu.reg(13)
    assert_equal Arm::Z_BIT | carry, cpu.cpsr
    cpu.step
    assert_equal 0x90, cpu.reg(14)
    assert_equal Arm::USER_MODE, cpu.cpsr
  end

  def test_conditional_execution_and_condition_flags
    cpu = run_words(
      [
        0xE3A00001, # mov r0, #1
        0xE3A01001, # mov r1, #1
        0xE1500001, # cmp r0, r1 (Z=1)
        0x03A02007, # moveq r2, #7
        0x13A03009, # movne r3, #9 (skipped)
        0xE1500002, # cmp r0, #2 (N=1)
        0xB3A04005, # movlt r4, #5
        0xA3A05006, # movge r5, #6 (skipped)
        0xE1700001, # cmn r0, r1 (2, flags clear)
        0x03A06008  # moveq r6, #8 (skipped)
      ]
    )
    assert_equal 7, cpu.reg(2)
    assert_equal 0, cpu.reg(3)
    assert_equal 5, cpu.reg(4)
    assert_equal 0, cpu.reg(5)
    assert_equal 0, cpu.reg(6)
    assert_equal Arm::USER_MODE, cpu.cpsr
  end

  def test_branches_link_bx_conditional_branch_and_mov_pc_lr
    cpu = run_words(
      [
        0xE3A00000, # 0: mov r0, #0
        0xEB000008, # 1: bl func (index 11)
        0xE3A01001, # 2: mov r1, #1
        0xE350002A, # 3: cmp r0, #42
        0x1A000007, # 4: bne fail (index 13)
        0x0A000002, # 5: beq equal (index 9)
        0xE3A02063, # 6: mov r2, #99 (wrong path)
        0xEA000005, # 7: b done (index 14)
        0xE1A00000, # 8: nop
        0xE3A02007, # 9: equal: mov r2, #7
        0xEA000002, # 10: b done (index 14)
        0xE3A0002A, # 11: func: mov r0, #42
        0xE12FFF1E, # 12: bx lr
        0xE3A02063, # 13: fail: mov r2, #99
        0xE3A03033, # 14: done: mov r3, #0x33
        0xE1A04000  # 15: mov r4, r0
      ]
    )
    assert_equal 42, cpu.reg(4)
    assert_equal 1, cpu.reg(1)
    assert_equal 7, cpu.reg(2)
    assert_equal 0x33, cpu.reg(3)
    assert_equal 0x10008, cpu.reg(14)
    mov_pc_cpu = run_words(
      [
        0xE3A00001, # 0: mov r0, #1
        0xEB000002, # 1: bl func (index 5)
        0xE2800001, # 2: add r0, r0, #1
        0xE1A01000, # 3: mov r1, r0
        0xEA000000, # 4: b over func (index 6 = EXIT)
        0xE1A0F00E  # 5: func: mov pc, lr
      ]
    )
    assert_equal 2, mov_pc_cpu.reg(1)
    assert_equal 0x10008, mov_pc_cpu.reg(14)
  end

  def test_loads_and_stores_word_byte_indexing_and_writeback
    cpu = run_words(
      [
        0xE3A00020, # mov r0, #0x20
        0xE3A010AA, # mov r1, #0xAA
        0xE5801000, # str r1, [r0]
        0xE5902000, # ldr r2, [r0]
        0xE5D03000, # ldrb r3, [r0]
        0xE3A01055, # mov r1, #0x55
        0xE5C01001, # strb r1, [r0, #1]
        0xE5904000, # ldr r4, [r0]
        0xE5905001, # ldr r5, [r0, #1]
        0xE5D06001, # ldrb r6, [r0, #1]
        0xE5A01004, # str r1, [r0, #4]!
        0xE410C004, # ldr r12, [r0], #-4
        0xE5108004, # ldr r8, [r0, #-4]
        0xE3A09002, # mov r9, #2
        0xE790A009, # ldr r10, [r0, r9]
        0xE790B109, # ldr r11, [r0, r9, lsl #2]
        0xE1A0E000  # mov r14, r0
      ]
    )
    assert_equal 0xAA, cpu.reg(2)
    assert_equal 0xAA, cpu.reg(3)
    assert_equal 0x55AA, cpu.reg(4)
    assert_equal 0x55, cpu.reg(5)
    assert_equal 0x55, cpu.reg(6)
    assert_equal 0x55, cpu.reg(12)
    assert_equal 0, cpu.reg(8)
    assert_equal 0x0055_0000, cpu.reg(10)
    assert_equal 0, cpu.reg(11)
    assert_equal 0x20, cpu.reg(14)
    assert_equal 0xAA, cpu.read_memory(0x20, 1).getbyte(0)
    assert_equal 0x55, cpu.read_memory(0x21, 1).getbyte(0)
    assert_equal 0x55, cpu.read_memory(0x24, 1).getbyte(0)
    cpu.reset
    assert_equal 0, cpu.read_memory(0x20, 1).getbyte(0)
    assert_equal 0, cpu.read_memory(0x21, 1).getbyte(0)
    assert_equal 0, cpu.read_memory(0x24, 1).getbyte(0)
  end

  def test_elf_data_bss_and_memory_inspection
    program = ArmProgram.new([0xE3A00000], data: "AB\x00C".b, bss: 8)
    cpu = Arm.new(program.bytes)
    assert_equal "AB\x00C".b, cpu.read_memory(0x10004, 4)
    assert_equal "\0" * 8, cpu.read_memory(0x10008, 8)
    cpu.write_memory(0x10005, 'Z')
    assert_equal 'AZ', cpu.read_memory(0x10004, 2)
    cpu.reset
    assert_equal "AB\x00C".b, cpu.read_memory(0x10004, 4)
  end

  def test_syscalls_write_exit_group_and_return_value
    cpu = machine(
      [
        0xE3A00002, # mov r0, #2 (stderr)
        0xE59F1014, # ldr r1, [pc, #20] -> literal at index 8
        0xE3A02003, # mov r2, #3
        0xE3A07004, # mov r7, #4 (write)
        0xEF000000, # svc 0
        0xE3A00007, # mov r0, #7
        0xE3A07001, # mov r7, #1 (exit)
        0xEF000000, # svc 0
        0x00010024  # .word data (data starts after 9 words at 0x10024)
      ],
      data: "hi\n"
    )
    5.times { cpu.step }
    assert_equal "hi\n", cpu.output
    assert_equal 3, cpu.reg(0)
    refute cpu.halted?
    3.times { cpu.step }
    assert cpu.halted?
    assert_equal 7, cpu.exit_code
    assert_equal 8, cpu.instructions
    group = machine([0xE3A00009, 0xE3A070F8, 0xEF000000])
    assert_equal '', group.run
    assert_equal 9, group.exit_code
    assert group.halted?
  end

  def test_syscall_errors
    bad_fd = machine([0xE3A00003, 0xE3A07004, 0xEF000000])
    error = assert_raises(Arm::Error) { bad_fd.run }
    assert_includes error.message, 'unsupported write file descriptor 3'
    bad_call = machine([0xE3A07063, 0xEF000000])
    error = assert_raises(Arm::Error) { bad_call.run }
    assert_includes error.message, 'unsupported ARM syscall 99'
    bad_address = machine([0xE3A00001, 0xE3E01000, 0xE3A02001, 0xE3A07004, 0xEF000000])
    error = assert_raises(Arm::Error) { bad_address.run }
    assert_includes error.message, 'memory access out of bounds at 0xFFFFFFFF'
  end

  def test_run_and_step_errors
    loop_cpu = machine([0xEAFFFFFE]) # b .
    error = assert_raises(Arm::Error) { loop_cpu.run(5) }
    assert_includes error.message, 'step limit exceeded (5)'
    assert_equal 5, loop_cpu.instructions
    error = assert_raises(Arm::Error) { loop_cpu.run(0) }
    assert_includes error.message, 'max_steps must be a positive Integer'
    error = assert_raises(Arm::Error) { loop_cpu.run('5') }
    assert_includes error.message, 'max_steps must be a positive Integer'
    cpu = Arm.load('hello.elf')
    cpu.run
    error = assert_raises(Arm::Error) { cpu.step }
    assert_includes error.message, 'cpu is halted'
    assert_equal HELLO, cpu.run
  end

  def test_memory_and_register_api_errors
    cpu = Arm.load('hello.elf')
    assert_equal 0x10000, cpu.memory_size - 0x1000
    error = assert_raises(Arm::Error) { cpu.read_memory(-1, 1) }
    assert_includes error.message, 'invalid memory address'
    error = assert_raises(Arm::Error) { cpu.read_memory(cpu.memory_size, 1) }
    assert_includes error.message, 'memory access out of bounds'
    error = assert_raises(Arm::Error) { cpu.write_memory(cpu.memory_size - 1, 'ab') }
    assert_includes error.message, 'memory access out of bounds'
    error = assert_raises(Arm::Error) { cpu.write_memory(0, 123) }
    assert_includes error.message, 'memory write must be a String'
    error = assert_raises(Arm::Error) { cpu.reg(16) }
    assert_includes error.message, 'register 16 out of range'
    error = assert_raises(Arm::Error) { cpu.set_reg(-1, 0) }
    assert_includes error.message, 'register -1 out of range'
    error = assert_raises(Arm::Error) { cpu.set_reg(0, 'x') }
    assert_includes error.message, 'register value must be an Integer'
    cpu.set_reg(0, -1)
    assert_equal 0xFFFF_FFFF, cpu.reg(0)
    bad_load = machine([0xE3E00000, 0xE5901000]) # mvn r0,#0; ldr r1,[r0]
    error = assert_raises(Arm::Error) { bad_load.run }
    assert_includes error.message, 'memory access out of bounds at 0xFFFFFFFF'
    bad_pc = Arm.load('hello.elf')
    bad_pc.set_reg(15, 0x10002)
    error = assert_raises(Arm::Error) { bad_pc.step }
    assert_includes error.message, 'unaligned program counter 0x00010002'
    bad_fetch = Arm.load('hello.elf')
    bad_fetch.set_reg(15, bad_fetch.memory_size)
    error = assert_raises(Arm::Error) { bad_fetch.step }
    assert_includes error.message, 'memory access out of bounds at 0x00011000'
  end

  def test_unsupported_instructions_conditions_and_thumb_bx
    coprocessor = machine([0xEE000000])
    error = assert_raises(Arm::Error) { coprocessor.run }
    assert_includes error.message, 'unsupported ARM instruction 0xEE000000 at 0x00010000'
    multiply = machine([0xE0000291])
    error = assert_raises(Arm::Error) { multiply.run }
    assert_includes error.message, 'unsupported ARM instruction 0xE0000291'
    thumb = machine([0xE3A00001, 0xE12FFF10]) # mov r0,#1; bx r0
    error = assert_raises(Arm::Error) { thumb.run }
    assert_includes error.message, 'Thumb state is not supported'
    nv = machine([0xF0000000])
    error = assert_raises(Arm::Error) { nv.run }
    assert_includes error.message, 'unsupported ARM condition 0xF'
  end

  def test_elf_loading_errors
    error = assert_raises(Arm::Error) { Arm.new(123) }
    assert_includes error.message, 'ARM executable must be a String'
    error = assert_raises(Arm::Error) { Arm.new('abc') }
    assert_includes error.message, 'ARM executable is too small'
    error = assert_raises(Arm::Error) { Arm.new('X' * 52) }
    assert_includes error.message, 'not an ELF executable'
    error = assert_raises(Arm::Error) { Arm.load('missing.elf') }
    assert_includes error.message, 'no file named missing.elf'
    bad_class = FIXTURE.dup
    bad_class.setbyte(4, 2)
    error = assert_raises(Arm::Error) { Arm.new(bad_class) }
    assert_includes error.message, 'only 32-bit ELF is supported'
    bad_data = FIXTURE.dup
    bad_data.setbyte(5, 2)
    error = assert_raises(Arm::Error) { Arm.new(bad_data) }
    assert_includes error.message, 'only little-endian ELF is supported'
    bad_machine = FIXTURE.dup
    bad_machine.setbyte(18, 3)
    bad_machine.setbyte(19, 0)
    error = assert_raises(Arm::Error) { Arm.new(bad_machine) }
    assert_includes error.message, 'not an ARM ELF executable'
    truncated = FIXTURE.byteslice(0, 80)
    error = assert_raises(Arm::Error) { Arm.new(truncated) }
    assert_includes error.message, 'program header table is outside the file'
    bad_segment = FIXTURE.dup
    bad_segment[52 + 16, 8] = [0x100000, 0x100000].pack('VV')
    error = assert_raises(Arm::Error) { Arm.new(bad_segment) }
    assert_includes error.message, 'loadable segment is outside the file'
    bad_entry = FIXTURE.dup
    bad_entry[24, 4] = [0x20000000].pack('V')
    error = assert_raises(Arm::Error) { Arm.new(bad_entry) }
    assert_includes error.message, 'entry point is outside loaded memory'
  end
end
