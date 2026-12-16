# Wasm, continued: executing a function's decoded instructions. Values are
# Ruby Integers wrapped to signed i32 (or i64 for memory transfers), with
# structured blocks, loops, branches and calls.
class Wasm
  LABEL_BLOCK = 0
  LABEL_LOOP = 1
  COMPARE_OPS = [
    OP_I32_EQZ, OP_I32_EQ, OP_I32_NE, OP_I32_LT_U, OP_I32_GT_U, OP_I32_LE_U, OP_I32_GE_U
  ].freeze
  HIGH_BYTE = 0x0100_0000_0000_0000

  class Label
    attr_reader :kind, :start_pc, :end_pc, :height

    def initialize(kind, start_pc, end_pc, height)
      @kind = kind
      @start_pc = start_pc
      @end_pc = end_pc
      @height = height
    end

    def loop? = @kind == LABEL_LOOP
  end

  private

  def run(function, args)
    locals = prepare_locals(function, args)
    stack = []
    labels = []
    ops = function.ops
    operands = function.operands
    pc = 0
    while pc < ops.size
      op = ops[pc]
      operand = operands[pc]
      pc += 1
      if control_op?(op)
        pc = control_step(function, op, operand, pc, stack, labels)
        return function_result(function, stack) if pc < 0
      else
        execute(op, operand, locals, stack)
      end
    end
    raise Error, 'function ended without an end instruction'
  end

  def prepare_locals(function, args)
    locals = []
    args.each do |arg|
      raise Error, 'only Integer arguments are supported' unless arg.is_a?(Integer)

      locals << wrap_i32(arg)
    end
    function.extra_locals.times { locals << 0 }
    locals
  end

  def control_op?(opcode)
    case opcode
    when OP_BLOCK, OP_LOOP, OP_END, OP_BR, OP_BR_IF, OP_BR_TABLE, OP_RETURN then true
    else false
    end
  end

  def control_step(function, opcode, operand, pos, stack, labels)
    case opcode
    when OP_BLOCK, OP_LOOP
      kind = opcode == OP_LOOP ? LABEL_LOOP : LABEL_BLOCK
      labels << Label.new(kind, pos - 1, operand, stack.size)
      pos
    when OP_END
      if labels.empty?
        expected = function.result_count
        raise Error, "expected #{expected} result(s), got #{stack.size}" unless stack.size == expected

        return -1
      end

      labels.pop
      pos
    when OP_RETURN then -1
    when OP_BR then branch(operand, stack, labels)
    when OP_BR_IF
      pop_stack(stack) == 0 ? pos : branch(operand, stack, labels)
    when OP_BR_TABLE then branch_from_table(function, operand, stack, labels)
    else raise Error, "unsupported instruction #{opcode}"
    end
  end

  def branch(depth, stack, labels)
    return -1 if depth == labels.size
    raise Error, "branch depth #{depth} out of range" if depth > labels.size

    index = labels.size - 1 - depth
    target = labels[index]
    keep = target.loop? ? index + 1 : index
    labels.pop while labels.size > keep
    stack.pop while stack.size > target.height
    target.loop? ? target.start_pc + 1 : target.end_pc + 1
  end

  def branch_from_table(function, table_index, stack, labels)
    index = pop_stack(stack) & I32_MASK
    targets = function.tables[table_index]
    chosen = index < targets.size - 1 ? targets[index] : targets[-1]
    branch(chosen, stack, labels)
  end

  def function_result(function, stack)
    return 0 if function.result_count == 0

    raise Error, 'stack underflow' if stack.empty?

    stack[-1]
  end

  def execute(opcode, operand, locals, stack)
    case opcode
    when OP_LOCAL_GET then stack << local_value(locals, operand)
    when OP_LOCAL_SET then locals[local_index(locals, operand)] = pop_stack(stack)
    when OP_LOCAL_TEE then local_tee(locals, stack, operand)
    when OP_GLOBAL_GET then stack << global_value(operand)
    when OP_GLOBAL_SET then global_set(operand, pop_stack(stack))
    when OP_I32_CONST then stack << wrap_i32(operand)
    when OP_I64_CONST then stack << operand
    when OP_CALL then call_function(operand, stack)
    when OP_SELECT then select_value(stack)
    when OP_UNREACHABLE then raise Error, 'unreachable instruction executed'
    when OP_I32_EQZ, OP_I32_EQ, OP_I32_NE, OP_I32_LT_U, OP_I32_GT_U, OP_I32_LE_U, OP_I32_GE_U
      execute_compare(opcode, stack)
    else
      if MEMORY_OPS.include?(opcode)
        execute_memory(opcode, operand, stack)
      else
        execute_i32_op(opcode, stack)
      end
    end
  end

  def execute_compare(opcode, stack)
    if opcode == OP_I32_EQZ
      stack << (pop_stack(stack) == 0 ? 1 : 0)
      return
    end
    left, right = pop2(stack)
    a = left & I32_MASK
    b = right & I32_MASK
    result = case opcode
             when OP_I32_EQ then a == b
             when OP_I32_NE then a != b
             when OP_I32_LT_U then a < b
             when OP_I32_GT_U then a > b
             when OP_I32_LE_U then a <= b
             else a >= b
             end
    stack << (result ? 1 : 0)
  end

  def execute_i32_op(opcode, stack)
    left, right = pop2(stack)
    case opcode
    when OP_I32_ADD then stack << wrap_i32(left + right)
    when OP_I32_SUB then stack << wrap_i32(left - right)
    when OP_I32_MUL then stack << wrap_i32(left * right)
    when OP_I32_AND then stack << wrap_i32(left & right)
    when OP_I32_OR then stack << wrap_i32(left | right)
    when OP_I32_XOR then stack << wrap_i32(left ^ right)
    when OP_I32_SHL then stack << wrap_i32(left << (right & 31))
    when OP_I32_SHR_U then stack << wrap_i32((left & I32_MASK) >> (right & 31))
    else raise Error, "unsupported instruction #{opcode}"
    end
  end

  def select_value(stack)
    raise Error, 'stack underflow' if stack.size < 3

    condition = stack.pop
    second = stack.pop
    first = stack.pop
    stack << (condition == 0 ? second : first)
  end

  def execute_memory(opcode, offset, stack)
    case opcode
    when OP_I32_LOAD then stack << wrap_i32(read_unsigned(stack, offset, 4))
    when OP_I32_LOAD8_U then stack << read_unsigned(stack, offset, 1)
    when OP_I32_LOAD16_U then stack << read_unsigned(stack, offset, 2)
    when OP_I64_LOAD then stack << read_i64(stack, offset)
    when OP_I32_STORE then write_i32(stack, offset, 4)
    when OP_I32_STORE8 then write_i32(stack, offset, 1)
    when OP_I32_STORE16 then write_i32(stack, offset, 2)
    when OP_I64_STORE then write_i64(stack, offset)
    else raise Error, "unsupported memory instruction #{opcode}"
    end
  end

  def read_unsigned(stack, offset, width)
    at = pop_address(stack, offset, width)
    value = 0
    index = 0
    while index < width
      value |= @memory.getbyte(at + index) << (index * 8)
      index += 1
    end
    value
  end

  def read_i64(stack, offset)
    at = pop_address(stack, offset, 8)
    low = @memory.getbyte(at) | (@memory.getbyte(at + 1) << 8) | (@memory.getbyte(at + 2) << 16) |
          (@memory.getbyte(at + 3) << 24) | (@memory.getbyte(at + 4) << 32) |
          (@memory.getbyte(at + 5) << 40) | (@memory.getbyte(at + 6) << 48)
    high = @memory.getbyte(at + 7)
    high >= 0x80 ? low + ((high - 256) * HIGH_BYTE) : low + (high * HIGH_BYTE)
  end

  def write_i32(stack, offset, width)
    raise Error, 'stack underflow' if stack.size < 2

    value = stack.pop
    at = pop_address(stack, offset, width)
    bits = value & I32_MASK
    index = 0
    while index < width
      @memory.setbyte(at + index, (bits >> (index * 8)) & 0xFF)
      index += 1
    end
  end

  def write_i64(stack, offset)
    raise Error, 'stack underflow' if stack.size < 2

    value = stack.pop
    at = pop_address(stack, offset, 8)
    index = 0
    while index < 8
      @memory.setbyte(at + index, (value >> (index * 8)) & 0xFF)
      index += 1
    end
  end

  def pop_address(stack, offset, width)
    raise Error, 'stack underflow' if stack.empty?

    at = effective_address(stack.pop, offset)
    raise Error, "memory access out of bounds at #{at}" if at < 0 || at + width > @memory.bytesize

    at
  end

  def call_function(index, stack)
    raise Error, "function index #{index} out of range" if index < 0 || index >= @functions.size

    function = @functions[index]
    args = []
    function.param_count.times { args << pop_stack(stack) }
    result = run(function, args.reverse)
    stack << result if function.result_count == 1
  end

  def local_value(locals, index)
    locals[local_index(locals, index)]
  end

  def local_index(locals, index)
    raise Error, "local index #{index} out of range" if index < 0 || index >= locals.size

    index
  end

  def local_tee(locals, stack, index)
    raise Error, 'stack underflow' if stack.empty?

    value = stack.pop
    stack << value
    locals[local_index(locals, index)] = value
  end

  def global_value(index)
    raise Error, "global index #{index} out of range" if index < 0 || index >= @globals.size

    @globals[index]
  end

  def global_set(index, value)
    raise Error, "global index #{index} out of range" if index < 0 || index >= @globals.size
    raise Error, "global #{index} is immutable" unless @global_mutable[index]

    @globals[index] = wrap_i32(value)
  end

  def pop_stack(stack)
    raise Error, 'stack underflow' if stack.empty?

    stack.pop
  end

  def pop2(stack)
    raise Error, 'stack underflow' if stack.size < 2

    right = stack.pop
    left = stack.pop
    [left, right]
  end

  def effective_address(address, offset)
    (address & I32_MASK) + offset
  end

  def wrap_i32(value)
    bits = value & I32_MASK
    bits >= I32_SIGN ? bits - I32_MOD : bits
  end
end
