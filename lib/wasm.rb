# A tiny WebAssembly interpreter for RubyOS. It loads the no_std Rust
# appliances add.wasm, counter.wasm, ttt.wasm (a best-of-one ldlt-ttt match)
# and checkers.wasm (an ldlt-checkers game and AI) and runs their exported
# functions on Ruby Integers:
#
#   m = Wasm.load('ttt.wasm')
#   m.call('place', 4) # => 0, legal
#   m.call('cell', 4)  # => 1, X
#
# It decodes the standard binary format: functions, one linear memory, globals
# and active data segments. Each instance has its own memory and globals.

class Wasm
  class Error < StandardError; end

  MAGIC = "\x00asm".freeze
  VERSION_BYTES = "\x01\x00\x00\x00".freeze

  SECTION_CUSTOM = 0
  SECTION_TYPE = 1
  SECTION_FUNCTION = 3
  SECTION_MEMORY = 5
  SECTION_GLOBAL = 6
  SECTION_EXPORT = 7
  SECTION_CODE = 10
  SECTION_DATA = 11

  TYPE_FUNC = 0x60
  TYPE_I32 = 0x7F
  EXPORT_FUNC = 0
  EMPTY_BLOCK = 0x40

  OP_UNREACHABLE = 0x00
  OP_BLOCK = 0x02
  OP_LOOP = 0x03
  OP_END = 0x0B
  OP_BR = 0x0C
  OP_BR_IF = 0x0D
  OP_BR_TABLE = 0x0E
  OP_RETURN = 0x0F
  OP_CALL = 0x10
  OP_SELECT = 0x1B
  OP_LOCAL_GET = 0x20
  OP_LOCAL_SET = 0x21
  OP_LOCAL_TEE = 0x22
  OP_GLOBAL_GET = 0x23
  OP_GLOBAL_SET = 0x24
  OP_I32_LOAD = 0x28
  OP_I64_LOAD = 0x29
  OP_I32_LOAD8_S = 0x2C
  OP_I32_LOAD8_U = 0x2D
  OP_I32_LOAD16_U = 0x2F
  OP_I32_STORE = 0x36
  OP_I64_STORE = 0x37
  OP_I32_STORE8 = 0x3A
  OP_I32_STORE16 = 0x3B
  OP_I32_CONST = 0x41
  OP_I64_CONST = 0x42
  OP_I32_EQZ = 0x45
  OP_I32_EQ = 0x46
  OP_I32_NE = 0x47
  OP_I32_LT_S = 0x48
  OP_I32_LT_U = 0x49
  OP_I32_GT_S = 0x4A
  OP_I32_GT_U = 0x4B
  OP_I32_LE_S = 0x4C
  OP_I32_LE_U = 0x4D
  OP_I32_GE_S = 0x4E
  OP_I32_GE_U = 0x4F
  OP_I32_ADD = 0x6A
  OP_I32_SUB = 0x6B
  OP_I32_MUL = 0x6C
  OP_I32_REM_U = 0x70
  OP_I32_AND = 0x71
  OP_I32_OR = 0x72
  OP_I32_XOR = 0x73
  OP_I32_SHL = 0x74
  OP_I32_SHR_S = 0x75
  OP_I32_SHR_U = 0x76
  OP_I32_ROTL = 0x77
  OP_MISC_PREFIX = 0xFC
  OP_MEMORY_COPY = 10

  NO_OPERAND_OPS = [
    OP_UNREACHABLE, OP_RETURN, OP_SELECT, OP_I32_EQZ, OP_I32_EQ, OP_I32_NE,
    OP_I32_LT_S, OP_I32_LT_U, OP_I32_GT_S, OP_I32_GT_U, OP_I32_LE_S, OP_I32_LE_U,
    OP_I32_GE_S, OP_I32_GE_U, OP_I32_ADD, OP_I32_SUB, OP_I32_MUL, OP_I32_REM_U,
    OP_I32_AND, OP_I32_OR, OP_I32_XOR, OP_I32_SHL, OP_I32_SHR_S, OP_I32_SHR_U,
    OP_I32_ROTL
  ].freeze
  INDEX_OPS = [
    OP_BR, OP_BR_IF, OP_CALL, OP_LOCAL_GET, OP_LOCAL_SET, OP_LOCAL_TEE,
    OP_GLOBAL_GET, OP_GLOBAL_SET
  ].freeze
  MEMORY_OPS = [
    OP_I32_LOAD, OP_I64_LOAD, OP_I32_LOAD8_S, OP_I32_LOAD8_U, OP_I32_LOAD16_U,
    OP_I32_STORE, OP_I64_STORE, OP_I32_STORE8, OP_I32_STORE16
  ].freeze

  PAGE_BYTES = 65_536
  I32_MASK = 0xFFFF_FFFF
  I32_SIGN = 0x8000_0000
  I32_MOD = 0x1_0000_0000

  # Bytes of a wasm section or function body, read in order.
  class Reader
    def initialize(bytes, start = 0, stop = bytes.bytesize)
      @bytes = bytes
      @start = start
      @stop = stop
    end

    def done? = @start >= @stop
    def remaining = @stop - @start

    def byte
      raise Error, 'unexpected end of wasm' if @start >= @stop

      value = @bytes.getbyte(@start)
      @start += 1
      value
    end

    def take(count)
      raise Error, 'unexpected end of wasm' if count < 0 || count > @stop - @start

      value = @bytes.byteslice(@start, count)
      @start += count
      value
    end

    # unsigned LEB128, at most five bytes for a 32-bit number
    def u32
      value = 0
      shift = 0
      loop do
        byte = self.byte
        raise Error, 'u32 overflow' if shift == 28 && (byte & 0x70) != 0

        value |= (byte & 0x7F) << shift
        return value if (byte & 0x80) == 0

        shift += 7
        raise Error, 'integer too long' if shift >= 35
      end
    end

    # signed LEB128 for i32.const, at most five bytes
    def s32
      value = 0
      shift = 0
      loop do
        byte = self.byte
        if shift == 28
          extra = byte & 0x78
          raise Error, 'integer too long' unless [0, 0x78].include?(extra)
        end
        value |= (byte & 0x7F) << shift
        shift += 7
        if (byte & 0x80) == 0
          value -= 1 << shift if (byte & 0x40) != 0
          return value
        end
        raise Error, 'integer too long' if shift >= 35
      end
    end

    # signed LEB128 for i64.const; the constants in these modules fit in 9 bytes
    def s64
      value = 0
      shift = 0
      loop do
        byte = self.byte
        value |= (byte & 0x7F) << shift
        shift += 7
        if (byte & 0x80) == 0
          if (byte & 0x40) != 0
            if shift == 63
              value -= 1 << 62
              value -= 1 << 62
            else
              value -= 1 << shift
            end
          end
          return value
        end
        raise Error, 'integer too long' if shift >= 63
      end
    end

    def name
      take(u32)
    end
  end

  # One decoded function body: its declared locals, opcodes and operands.
  class Code
    attr_reader :extra_locals, :ops, :operands, :tables, :block_results

    def initialize(extra_locals, ops, operands, tables, block_results)
      @extra_locals = extra_locals
      @ops = ops
      @operands = operands
      @tables = tables
      @block_results = block_results
    end
  end

  class Function
    attr_reader :param_count, :result_count, :extra_locals, :ops, :operands, :tables, :block_results

    def initialize(param_count, result_count, code)
      @param_count = param_count
      @result_count = result_count
      @extra_locals = code.extra_locals
      @ops = code.ops
      @operands = code.operands
      @tables = code.tables
      @block_results = code.block_results
    end
  end

  # reads bytes from a RubyOS file (the appliances are default files)
  def self.load(name)
    raise Error, "no file named #{name}" unless RubyOS.files.exist?(name)

    new(RubyOS.files.read(name))
  end

  def initialize(bytes)
    raise Error, 'wasm module must be a String' unless bytes.is_a?(String)

    @type_params = []
    @type_results = []
    @type_indices = []
    @codes = []
    @exports = {}
    @globals = []
    @global_mutable = []
    @memory_min_pages = 0
    @data_offsets = []
    @data_segments = []
    decode(bytes)
    build_functions
    @memory = "\0" * (@memory_min_pages * PAGE_BYTES)
    apply_data
  end

  # keeps irb from printing a megabyte of linear memory after an assignment
  def inspect
    "#<Wasm exports=#{@exports.keys.join(',')} memory=#{@memory.bytesize}>"
  end

  def call(name, *args)
    raise Error, "no exported function named #{name}" unless @exports.key?(name)

    function = @functions[@exports[name]]
    unless args.size == function.param_count
      raise Error, "#{name} expects #{function.param_count} arguments, got #{args.size}"
    end

    run(function, args)
  end

  private

  def decode(bytes)
    reader = Reader.new(bytes)
    raise Error, 'not a WebAssembly module' unless reader.take(4) == MAGIC
    raise Error, 'unsupported WebAssembly version' unless reader.take(4) == VERSION_BYTES

    until reader.done?
      id = reader.byte
      section = Reader.new(reader.take(reader.u32))
      parse_section(id, section)
      raise Error, "trailing bytes in section #{id}" unless id == SECTION_CUSTOM || section.done?
    end
  end

  def parse_section(id, section)
    case id
    when SECTION_CUSTOM then nil
    when SECTION_TYPE then parse_types(section)
    when SECTION_FUNCTION then parse_functions(section)
    when SECTION_MEMORY then parse_memory(section)
    when SECTION_GLOBAL then parse_globals(section)
    when SECTION_EXPORT then parse_exports(section)
    when SECTION_CODE then parse_code(section)
    when SECTION_DATA then parse_data(section)
    else raise Error, "unsupported section #{id}"
    end
  end

  def parse_types(reader)
    count = reader.u32
    raise Error, 'type count too large' if count > reader.remaining

    count.times do
      raise Error, 'only function types are supported' unless reader.byte == TYPE_FUNC

      params = reader.u32
      check_i32_types(reader, params)
      results = reader.u32
      raise Error, 'only zero or one i32 result is supported' if results > 1

      check_i32_types(reader, results)
      @type_params << params
      @type_results << results
    end
  end

  def check_i32_types(reader, count)
    raise Error, 'too many parameters or results' if count > reader.remaining

    count.times do
      raise Error, 'only i32 types are supported' unless reader.byte == TYPE_I32
    end
  end

  def parse_functions(reader)
    count = reader.u32
    raise Error, 'function count too large' if count > reader.remaining

    count.times { @type_indices << reader.u32 }
  end

  # one linear memory, zero-filled to its declared initial size
  def parse_memory(reader)
    count = reader.u32
    raise Error, 'only one memory is supported' unless count == 1

    flags = reader.byte
    raise Error, 'unsupported memory limits' if flags > 1

    @memory_min_pages = reader.u32
    reader.u32 if flags == 1
  end

  def parse_globals(reader)
    count = reader.u32
    raise Error, 'global count too large' if count > reader.remaining

    count.times do
      raise Error, 'only i32 globals are supported' unless reader.byte == TYPE_I32

      flags = reader.byte
      raise Error, 'unsupported global mutability' if flags > 1

      @global_mutable << (flags == 1)
      @globals << parse_i32_const_expr(reader)
    end
  end

  def parse_i32_const_expr(reader)
    raise Error, 'only i32.const initializers are supported' unless reader.byte == OP_I32_CONST

    value = wrap_i32(reader.s32)
    raise Error, 'constant expression must end with end' unless reader.byte == OP_END

    value
  end

  def parse_exports(reader)
    count = reader.u32
    raise Error, 'export count too large' if count > reader.remaining

    count.times do
      name = reader.name
      kind = reader.byte
      index = reader.u32
      @exports[name] = index if kind == EXPORT_FUNC
    end
  end

  def parse_code(reader)
    count = reader.u32
    raise Error, 'code count too large' if count > reader.remaining

    count.times { @codes << parse_body(Reader.new(reader.take(reader.u32))) }
  end

  def parse_data(reader)
    count = reader.u32
    raise Error, 'data segment count too large' if count > reader.remaining

    count.times do
      raise Error, 'unsupported data segment' unless reader.u32 == 0

      @data_offsets << parse_i32_const_expr(reader)
      @data_segments << reader.take(reader.u32)
    end
  end

  def parse_body(reader)
    groups = reader.u32
    raise Error, 'local group count too large' if groups > reader.remaining

    extra_locals = 0
    groups.times do
      count = reader.u32
      raise Error, 'only i32 locals are supported' unless reader.byte == TYPE_I32

      extra_locals += count
    end
    ops = []
    operands = []
    tables = []
    block_results = []
    parse_instructions(reader, ops, operands, tables, block_results, [])
    Code.new(extra_locals, ops, operands, tables, block_results)
  end

  def parse_instructions(reader, ops, operands, tables, block_results, blocks)
    loop do
      op = reader.byte
      if op == OP_END
        ops << op
        operands << 0
        block_results << 0
        if blocks.empty?
          raise Error, 'code after function end' unless reader.done?

          break
        end
        operands[blocks.pop] = ops.size - 1
      elsif [OP_BLOCK, OP_LOOP].include?(op)
        block_type = reader.byte
        arity = if block_type == EMPTY_BLOCK
                  0
                elsif block_type == TYPE_I32
                  1
                else
                  raise Error, format('unsupported block type 0x%02X', block_type)
                end
        ops << op
        operands << 0
        block_results << arity
        blocks << (ops.size - 1)
      else
        ops << op
        operands << instruction_operand(reader, op, tables)
        block_results << 0
      end
    end
  end

  def instruction_operand(reader, opcode, tables)
    return 0 if NO_OPERAND_OPS.include?(opcode)
    return reader.u32 if INDEX_OPS.include?(opcode)
    return reader.s32 if opcode == OP_I32_CONST
    return reader.s64 if opcode == OP_I64_CONST

    if MEMORY_OPS.include?(opcode)
      reader.u32 # alignment hint
      return reader.u32
    end
    if opcode == OP_BR_TABLE
      targets = []
      reader.u32.times { targets << reader.u32 }
      targets << reader.u32
      tables << targets
      return tables.size - 1
    end
    if opcode == OP_MISC_PREFIX
      sub = reader.u32
      raise Error, "unsupported instruction 0xFC #{sub}" unless sub == OP_MEMORY_COPY

      destination_memory = reader.u32
      source_memory = reader.u32
      raise Error, 'only memory 0 is supported' unless destination_memory == 0 && source_memory == 0

      return sub
    end
    raise Error, format('unsupported instruction 0x%02X', opcode)
  end

  def build_functions
    raise Error, 'function and code section counts differ' unless @type_indices.size == @codes.size

    @functions = []
    @type_indices.each_with_index do |type_index, index|
      raise Error, "bad type index #{type_index}" if type_index >= @type_params.size

      @functions << Function.new(@type_params[type_index], @type_results[type_index], @codes[index])
    end
    @exports.each do |name, index|
      raise Error, "export #{name} points at missing function #{index}" if index >= @functions.size
    end
  end

  def apply_data
    @data_segments.each_with_index do |segment, index|
      at = @data_offsets[index]
      raise Error, "data segment out of bounds at #{at}" if at < 0 || at + segment.bytesize > @memory.bytesize

      segment.bytesize.times { |i| @memory.setbyte(at + i, segment.getbyte(i)) }
    end
  end
end

require_relative 'wasm_run'
