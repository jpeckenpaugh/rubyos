# Arm, continued: decoding and executing ARM state instructions. The subset is
# the one needed by static ARM Linux user-mode Hello World programs, with the
# Linux ARM EABI write/exit syscalls used for output and termination.
class Arm
  COND_EQ = 0
  COND_NE = 1
  COND_CS = 2
  COND_CC = 3
  COND_MI = 4
  COND_PL = 5
  COND_VS = 6
  COND_VC = 7
  COND_HI = 8
  COND_LS = 9
  COND_GE = 10
  COND_LT = 11
  COND_GT = 12
  COND_LE = 13
  COND_AL = 14

  OP_AND = 0
  OP_EOR = 1
  OP_SUB = 2
  OP_RSB = 3
  OP_ADD = 4
  OP_ADC = 5
  OP_SBC = 6
  OP_RSC = 7
  OP_TST = 8
  OP_TEQ = 9
  OP_CMP = 10
  OP_CMN = 11
  OP_ORR = 12
  OP_MOV = 13
  OP_BIC = 14
  OP_MVN = 15

  COMPARE_OPS = [OP_TST, OP_TEQ, OP_CMP, OP_CMN].freeze
  WRITE_FDS = [1, 2].freeze

  SHIFT_LSL = 0
  SHIFT_LSR = 1
  SHIFT_ASR = 2
  SHIFT_ROR = 3

  BX_MASK = 0x0FFF_FFF0
  BX_VALUE = 0x012F_FF10
  BRANCH_MASK = 0x0E00_0000
  BRANCH_VALUE = 0x0A00_0000
  SVC_MASK = 0x0F00_0000
  SVC_VALUE = 0x0F00_0000
  DP_MASK = 0x0C00_0000
  TRANSFER_MASK = 0x0C00_0000
  TRANSFER_VALUE = 0x0400_0000
  EXTRA_MASK = 0x0E00_0090
  EXTRA_VALUE = 0x0000_0090

  SYSCALL_EXIT = 1
  SYSCALL_WRITE = 4
  SYSCALL_EXIT_GROUP = 248

  private

  def execute(instruction)
    condition = (instruction >> 28) & 0xF
    raise Error, format('unsupported ARM condition 0x%X', condition) if condition == 0xF
    return unless condition_met?(condition)

    if (instruction & BX_MASK) == BX_VALUE
      execute_bx(instruction)
    elsif (instruction & BRANCH_MASK) == BRANCH_VALUE
      execute_branch(instruction)
    elsif (instruction & SVC_MASK) == SVC_VALUE
      execute_svc
    elsif (instruction & DP_MASK) == 0 && (instruction & EXTRA_MASK) != EXTRA_VALUE
      execute_data_processing(instruction)
    elsif (instruction & TRANSFER_MASK) == TRANSFER_VALUE
      execute_transfer(instruction)
    else
      unsupported(instruction)
    end
  end

  def unsupported(instruction)
    raise Error, format('unsupported ARM instruction 0x%08X at 0x%08X', instruction, @current_pc)
  end

  def condition_met?(condition)
    n = (@cpsr & N_BIT) != 0
    z = (@cpsr & Z_BIT) != 0
    c = (@cpsr & C_BIT) != 0
    v = (@cpsr & V_BIT) != 0
    case condition
    when COND_EQ then z
    when COND_NE then !z
    when COND_CS then c
    when COND_CC then !c
    when COND_MI then n
    when COND_PL then !n
    when COND_VS then v
    when COND_VC then !v
    when COND_HI then c && !z
    when COND_LS then !c || z
    when COND_GE then n == v
    when COND_LT then n != v
    when COND_GT then !z && n == v
    when COND_LE then z || n != v
    when COND_AL then true
    else raise Error, format('unsupported ARM condition 0x%X', condition)
    end
  end

  def reg_value(index)
    if index == 15
      wrap(@current_pc + 8)
    else
      unsigned(@regs[index])
    end
  end

  def write_reg(index, value)
    bits = value & MASK
    if index == 15
      branch_to(bits)
    else
      @regs[index] = wrap(bits)
    end
  end

  def branch_to(address)
    bits = address & MASK
    raise Error, format('unaligned branch target 0x%08X', bits) if (bits & 3) != 0

    @next_pc = bits
  end

  def execute_bx(instruction)
    target = reg_value(instruction & 0xF)
    raise Error, 'Thumb state is not supported' if (target & 1) != 0

    branch_to(target & 0xFFFF_FFFE)
  end

  def execute_branch(instruction)
    offset = instruction & 0x00FF_FFFF
    offset -= 0x0100_0000 if (offset & 0x0080_0000) != 0
    target = wrap(@current_pc + 8 + (offset << 2))
    @regs[14] = wrap(@current_pc + 4) if (instruction & 0x0100_0000) != 0
    branch_to(target)
  end

  def execute_data_processing(instruction)
    immediate = (instruction & 0x0200_0000) != 0
    opcode = (instruction >> 21) & 0xF
    set_s = (instruction & 0x0010_0000) != 0
    rn = (instruction >> 16) & 0xF
    rd = (instruction >> 12) & 0xF
    left = reg_value(rn)
    right, shift_carry = operand2(instruction, immediate)
    result, carry, overflow, arithmetic, write = data_operation(opcode, left, right, shift_carry)
    update_arithmetic_flags(result, carry, overflow) if arithmetic && (set_s || comparison?(opcode))
    update_logical_flags(result, shift_carry) if !arithmetic && (set_s || comparison?(opcode))
    return unless write

    raise Error, 'S-bit write to the program counter is not supported' if set_s && rd == 15

    write_reg(rd, result)
  end

  def comparison?(opcode)
    COMPARE_OPS.include?(opcode)
  end

  # Returns [result, carry, overflow, arithmetic_flags?, write_rd?].
  def data_operation(opcode, left, right, shift_carry)
    case opcode
    when OP_AND then [left & right, shift_carry, false, false, true]
    when OP_EOR then [left ^ right, shift_carry, false, false, true]
    when OP_SUB then subtract(left, right, 0)
    when OP_RSB then subtract(right, left, 0)
    when OP_ADD then add(left, right, 0)
    when OP_ADC then add(left, right, carry_bit)
    when OP_SBC then subtract(left, right, carry_bit ^ 1)
    when OP_RSC then subtract(right, left, carry_bit ^ 1)
    when OP_TST then [left & right, shift_carry, false, false, false]
    when OP_TEQ then [left ^ right, shift_carry, false, false, false]
    when OP_CMP
      result, carry, overflow = subtract(left, right, 0)
      [result, carry, overflow, true, false]
    when OP_CMN
      result, carry, overflow = add(left, right, 0)
      [result, carry, overflow, true, false]
    when OP_ORR then [left | right, shift_carry, false, false, true]
    when OP_MOV then [right, shift_carry, false, false, true]
    when OP_BIC then [left & (~right & MASK), shift_carry, false, false, true]
    else [~right & MASK, shift_carry, false, false, true]
    end
  end

  def add(left, right, carry_in)
    sum = left + right + carry_in
    result = sum & MASK
    carry = sum > MASK
    signed_sum = wrap(left) + wrap(right) + carry_in
    overflow = signed_sum < -SIGN || signed_sum >= SIGN
    [result, carry, overflow, true, true]
  end

  def subtract(left, right, borrow)
    difference = left - right - borrow
    result = difference & MASK
    carry = difference >= 0
    signed_difference = wrap(left) - wrap(right) - borrow
    overflow = signed_difference < -SIGN || signed_difference >= SIGN
    [result, carry, overflow, true, true]
  end

  def carry_bit
    (@cpsr & C_BIT) == 0 ? 0 : 1
  end

  def update_arithmetic_flags(result, carry, overflow)
    n = (result & N_BIT) != 0
    set_flags(n, result == 0, carry, overflow)
  end

  def update_logical_flags(result, carry)
    n = (result & N_BIT) != 0
    v = (@cpsr & V_BIT) != 0
    set_flags(n, result == 0, carry, v)
  end

  def set_flags(neg, zero, carry, overflow)
    flags = 0
    flags |= N_BIT if neg
    flags |= Z_BIT if zero
    flags |= C_BIT if carry
    flags |= V_BIT if overflow
    @cpsr = (@cpsr & (MASK ^ FLAGS_MASK)) | flags
  end

  def operand2(instruction, immediate)
    old_carry = (@cpsr & C_BIT) != 0
    if immediate
      rotate_immediate(instruction & 0xFF, ((instruction >> 8) & 0xF) * 2, old_carry)
    else
      rm = instruction & 0xF
      shift_type = (instruction >> 5) & 3
      if (instruction & 0x10) == 0
        amount = (instruction >> 7) & 0x1F
        shift_immediate(reg_value(rm), shift_type, amount, old_carry)
      else
        rs = (instruction >> 8) & 0xF
        shift_register(reg_value(rm), shift_type, reg_value(rs) & 0xFF, old_carry)
      end
    end
  end

  def rotate_immediate(value, amount, old_carry)
    return [value, old_carry] if amount == 0

    result = rotate_right(value, amount)
    [result, (result & N_BIT) != 0]
  end

  def rotate_right(value, amount)
    ((value >> amount) | (value << (32 - amount))) & MASK
  end

  # Immediate shift forms; returns [result, carry_out].
  def shift_immediate(value, shift_type, amount, old_carry)
    case shift_type
    when SHIFT_LSL
      return [value, old_carry] if amount == 0

      [(value << amount) & MASK, ((value >> (32 - amount)) & 1) != 0]
    when SHIFT_LSR
      actual = amount == 0 ? 32 : amount
      [shift_right(value, actual), ((value >> (actual - 1)) & 1) != 0]
    when SHIFT_ASR
      actual = amount == 0 ? 32 : amount
      [shift_right_arithmetic(value, actual), ((value >> (actual - 1)) & 1) != 0]
    else
      return rrx(value, old_carry) if amount == 0

      [rotate_right(value, amount), ((value >> (amount - 1)) & 1) != 0]
    end
  end

  # Register shift forms; returns [result, carry_out].
  def shift_register(value, shift_type, amount, old_carry)
    return [value, old_carry] if amount == 0

    case shift_type
    when SHIFT_LSL
      if amount < 32
        [(value << amount) & MASK, ((value >> (32 - amount)) & 1) != 0]
      elsif amount == 32
        [0, (value & 1) != 0]
      else
        [0, false]
      end
    when SHIFT_LSR
      if amount < 32
        [value >> amount, ((value >> (amount - 1)) & 1) != 0]
      elsif amount == 32
        [0, (value & N_BIT) != 0]
      else
        [0, false]
      end
    when SHIFT_ASR
      if amount < 32
        [shift_right_arithmetic(value, amount), ((value >> (amount - 1)) & 1) != 0]
      else
        [shift_right_arithmetic(value, 31), (value & N_BIT) != 0]
      end
    else
      rotation = amount & 31
      return [value, (value & N_BIT) != 0] if rotation == 0

      [rotate_right(value, rotation), ((value >> (rotation - 1)) & 1) != 0]
    end
  end

  def rrx(value, old_carry)
    result = (old_carry ? N_BIT : 0) | (value >> 1)
    [result, (value & 1) != 0]
  end

  def shift_right(value, amount)
    amount >= 32 ? 0 : value >> amount
  end

  def shift_right_arithmetic(value, amount)
    signed = value >= SIGN ? value - MOD : value
    (signed >> amount) & MASK
  end

  def execute_transfer(instruction)
    register_offset = (instruction & 0x0200_0000) != 0
    pre_indexed = (instruction & 0x0100_0000) != 0
    add_offset = (instruction & 0x0080_0000) != 0
    byte = (instruction & 0x0040_0000) != 0
    writeback = (instruction & 0x0020_0000) != 0
    load = (instruction & 0x0010_0000) != 0
    rn = (instruction >> 16) & 0xF
    rd = (instruction >> 12) & 0xF
    unsupported(instruction) if register_offset && (instruction & 0x10) != 0

    offset = transfer_offset(instruction, register_offset)
    base = reg_value(rn)
    address = add_offset ? ((base + offset) & MASK) : ((base - offset) & MASK)
    effective = pre_indexed ? address : base
    store_value = load ? 0 : reg_value(rd)
    write_reg(rn, address) if !pre_indexed || writeback
    if load
      value = byte ? read_byte(effective) : read_word(effective)
      write_reg(rd, value)
    elsif byte
      write_byte(effective, store_value & BYTE_MASK)
    else
      write_word(effective, store_value)
    end
  end

  def transfer_offset(instruction, register_offset)
    return instruction & 0xFFF unless register_offset

    rm = instruction & 0xF
    shift_type = (instruction >> 5) & 3
    amount = (instruction >> 7) & 0x1F
    shift_immediate(reg_value(rm), shift_type, amount, false)[0] & MASK
  end

  def execute_svc
    number = reg_value(7) & MASK
    case number
    when SYSCALL_EXIT, SYSCALL_EXIT_GROUP
      @exit_code = reg_value(0) & BYTE_MASK
      @halted = true
    when SYSCALL_WRITE
      syscall_write
    else
      raise Error, format('unsupported ARM syscall %d at 0x%08X', number, @current_pc)
    end
  end

  def syscall_write
    fd = reg_value(0) & MASK
    address = reg_value(1) & MASK
    length = reg_value(2) & MASK
    raise Error, format('unsupported write file descriptor %d at 0x%08X', fd, @current_pc) unless WRITE_FDS.include?(fd)

    check_memory_range(address, length)
    index = 0
    while index < length
      @output << @memory.getbyte(address + index).chr
      index += 1
    end
    @regs[0] = wrap(length)
  end
end
