# crystal: strict

class Crystal::WasmGC::Lowering
  private def number(node : NumberLiteral) : Nil
    type = node.type
    if type == @program.float64
      code.double(node.value.to_f64)
    elsif type == @program.float32
      code.single(node.value.to_f32)
    elsif type.is_a?(IntegerType) && type.bytes <= 4
      code.i(node.integer_value.to_i32!)
    elsif type.is_a?(IntegerType) && type.bytes == 8
      code.wide(node.integer_value.to_i64!)
    else
      node.raise "wasm32-gc does not support #{type} (unsupported number)"
    end
  end

  private def arithmetic(node : Call, target : Def, receiver : UInt32, argument : UInt32) : Nil
    type = target.owner
    other = target.args.first.type
    operation = target.name
    if type != other
      # Only the widening integer path handles differing operand types.
      unless type.is_a?(IntegerType) && other.is_a?(IntegerType) && type.bytes <= 4 && other.bytes <= 4
        node.raise "wasm32-gc does not support #{type} #{operation} #{other}"
      end
      case operation
      when "==", "!=", "<", "<=", ">", ">="
        extend_integer(receiver, type)
        extend_integer(argument, other)
        comparison(node, 0x51_u8, true, true)
        return
      when "+", "-", "*"
        # Both operands are extended before the range check below.
      else
        node.raise "wasm32-gc does not support #{type} #{operation} #{other}"
      end
    end
    if type.is_a?(FloatType)
      code.load(receiver).load(argument)
      offset = type.bytes == 4 ? 0_u8 : 6_u8
      case operation
      when "+" then code.op(type.bytes == 4 ? 0x92_u8 : 0xa0_u8)
      when "-" then code.op(type.bytes == 4 ? 0x93_u8 : 0xa1_u8)
      when "*" then code.op(type.bytes == 4 ? 0x94_u8 : 0xa2_u8)
      when "/" then code.op(type.bytes == 4 ? 0x95_u8 : 0xa3_u8)
      else          comparison(node, 0x5b_u8 + offset, false, false)
      end
    elsif type.is_a?(IntegerType)
      if operation == "unsafe_div" || operation == "unsafe_mod"
        # The prelude checks zero and MIN / -1 before entering Wasm div_s.
        opcode = type.bytes == 8 ? 0x7f_u8 : 0x6d_u8
        opcode += 2_u8 if operation == "unsafe_mod"
        opcode += 1_u8 if type.unsigned?
        code.load(receiver).load(argument).op(opcode)
      elsif operation == "+" || operation == "-" || operation == "*"
        if operation == "*" && type == @program.uint32 && narrow_unsigned?(node.obj) && narrow_unsigned?(node.args.first)
          # Even 65535 squared fits in UInt32. Only trust a primitive
          # widening conversion, since user-defined to_u32 may return more.
          code.load(receiver).load(argument).op(0x6c)
        elsif type.unsigned? && type.bytes <= 4 && type == target.args.first.type && operation == "+"
          # Narrow sums fit in i32. A full-width unsigned sum overflows
          # precisely when the result is smaller than either operand.
          result = @frame.reserve(I32)
          code.load(receiver).load(argument).op(0x6a).op(0x22).u(result)
          if type.bytes == 4
            code.load(receiver).op(0x49)
          else
            code.i(type.range.last.to_i32).op(0x4b)
          end
          overflow
          code.load(result)
        elsif type.bytes == 8
          checked_wide(operation, type.signed?, receiver, argument)
        else
          extend_integer(receiver, type)
          extend_integer(argument, target.args.first.type)
          code.op(operation == "+" ? 0x7c_u8 : operation == "-" ? 0x7d_u8 : 0x7e_u8)
          check_range(type)
        end
      else
        code.load(receiver).load(argument)
        comparison(node, type.bytes == 8 ? 0x51_u8 : 0x46_u8, true, type.signed?)
      end
    elsif type == @program.char || type == @program.bool
      code.load(receiver).load(argument)
      comparison(node, 0x46_u8, true, false)
    else
      node.raise "wasm32-gc does not support #{type} operator #{operation}"
    end
  end

  private def narrow_unsigned?(node : ASTNode?) : Bool
    return false unless node.is_a?(Call) && node.type == @program.uint32
    targets = node.target_defs
    return false unless targets && targets.size == 1
    target = targets.first
    body = target.body
    (target.owner == @program.uint16 || target.owner == @program.uint8) && body.is_a?(Primitive) && body.name == "convert"
  end

  private def comparison(node : Call, base : UInt8, integer : Bool, signed : Bool) : Nil
    step = integer ? 2_u8 : 1_u8
    less = base + (integer && !signed ? 3_u8 : 2_u8)
    case node.name
    when "==" then code.op(base)
    when "!=" then code.op(base + 1_u8)
    when "<"  then code.op(less)
    when ">"  then code.op(less + step)
    when "<=" then code.op(less + 2_u8 * step)
    when ">=" then code.op(less + 3_u8 * step)
    else           node.raise "wasm32-gc does not support operator #{node.name}"
    end
  end

  private def extend_integer(slot : UInt32, type : Type) : Nil
    code.load(slot)
    return if type.is_a?(IntegerType) && type.bytes == 8
    code.op(type.is_a?(IntegerType) && type.signed? ? 0xac_u8 : 0xad_u8)
  end

  private def convert(node : Call, source : Type, destination : Type, receiver : UInt32, checked : Bool) : Nil
    if source.is_a?(IntegerType) && destination.is_a?(IntegerType)
      if destination.bytes == 8
        extend_integer(receiver, source)
        if checked && source.signed? != destination.signed? && (source.signed? || source.bytes == 8)
          result = @frame.reserve(I64)
          code.op(0x22).u(result).wide(0).op(0x53)
          overflow
          code.load(result)
        end
      elsif checked && !source.subset_of?(destination)
        extend_integer(receiver, source)
        check_range(destination, source.unsigned? && source.bytes == 8)
      else
        code.load(receiver)
        code.op(0xa7) if source.bytes == 8
        if !checked && destination.bytes < 4
          if destination.signed?
            code.op(destination.bytes == 1 ? 0xc0_u8 : 0xc1_u8)
          else
            code.i(destination.range.last.to_i32).op(0x71)
          end
        end
      end
    elsif source.is_a?(IntegerType) && destination.is_a?(FloatType)
      opcode = destination.bytes == 4 ? 0xb2_u8 : 0xb7_u8
      opcode += 2_u8 if source.bytes == 8
      opcode += 1_u8 if source.unsigned?
      code.load(receiver).op(opcode)
    elsif source.is_a?(FloatType) && destination.is_a?(FloatType)
      code.load(receiver)
      code.op(destination.bytes == 4 ? 0xb6_u8 : 0xbb_u8) if source != destination
    elsif source == @program.char && destination == @program.int32
      code.load(receiver)
    elsif source.is_a?(IntegerType) && destination == @program.char
      code.load(receiver)
      code.op(0xa7) if source.bytes == 8
    else
      node.raise "wasm32-gc does not support conversion from #{source} to #{destination}"
    end
  end

  # Signed addition overflows when both operands differ in sign from the
  # result. Subtraction flips the second operand's sign test.
  private def checked_wide(operation : String, signed : Bool, left : UInt32, right : UInt32) : Nil
    result = @frame.reserve(I64)
    code.load(left).load(right)
    code.op(operation == "+" ? 0x7c_u8 : operation == "-" ? 0x7d_u8 : 0x7e_u8).store(result)
    if operation == "*"
      code.load(right).op(0x50)
      enter(4, I32)
      code.i(0).op(5)
      if signed
        # Guard the only signed division that traps, even for a wrapped product.
        code.load(right).wide(-1).op(0x51)
        enter(4, I32)
        code.load(left).wide(Int64::MIN).op(0x51).op(5)
      end
      code.load(result).load(right).op(signed ? 0x7f_u8 : 0x80_u8).load(left).op(0x52)
      leave if signed
      leave
    elsif signed
      code.load(left).load(result).op(0x85)
      code.load(right).load(operation == "+" ? result : left).op(0x85).op(0x83).wide(0).op(0x53)
    else
      code.load(result).load(left).op(operation == "+" ? 0x54_u8 : 0x56_u8)
    end
    overflow
    code.load(result)
  end

  private def check_range(type : IntegerType, unsigned_source : Bool = false) : Nil
    value = @frame.reserve(I64)
    code.store(value)
    minimum, maximum = type.range
    if type.signed? && !unsigned_source
      code.load(value).wide(minimum.to_i64).op(0x53)
      code.load(value).wide(maximum.to_i64).op(0x55).op(0x72)
    else
      code.load(value).wide(maximum.to_i64).op(0x56)
    end
    overflow
    code.load(value).op(0xa7)
  end

  private def overflow : Nil
    enter(4)
    string("Arithmetic overflow")
    construct(@program.lookup_type(Path.global("OverflowError")))
    code.op(8).u(@exception_tag)
    leave
  end

  private def print_value(type : Type, argument : UInt32) : Nil
    code.load(argument)
    if type == @program.string
      write_string(1)
      return
    elsif type == @program.bool
      enter(4, @plan.storage(@program.string))
      string("true")
      code.op(5)
      string("false")
      leave
      write_string(1)
      return
    elsif type == @program.char
      print_char(argument)
    elsif type.is_a?(FloatType)
      code.op(0xbb) if type.bytes == 4
      print_decimal
    elsif type.is_a?(IntegerType)
      print_integer(type.signed?, type.bytes == 8)
    end
    write_byte(1, 10)
  end

  private def print_char(argument : UInt32) : Nil
    code.op(0x1a)
    {0x80, 0x800, 0x10000, 0x110000}.each_with_index do |limit, extra|
      code.load(argument).i(limit).op(0x49)
      enter(4)
      code.i(1).load(argument).i(extra * 6).op(0x76).i({0, 0xc0, 0xe0, 0xf0}[extra]).op(0x72)
      output_byte
      extra.times do |index|
        code.i(1).load(argument).i((extra - index - 1) * 6).op(0x76).i(63).op(0x71).i(128).op(0x72)
        output_byte
      end
      code.op(5)
    end
    4.times { leave }
  end

  private def output_byte : Nil
    code.i(1).gc(6).u(BYTES).i(0).i(1).op(0x10).u(@write)
  end

  # Unsigned magnitude also handles the signed minimum.
  private def print_integer(signed : Bool, wide : Bool = false) : Nil
    storage = wide ? I64 : I32
    value = @frame.reserve(storage)
    bytes = @frame.reserve(HeapRef.new(BYTES))
    offset = @frame.reserve(I32)
    length = wide ? 20 : 10
    code.store(value)
    if signed
      wide ? code.load(value).wide(0).op(0x53) : code.load(value).i(0).op(0x48)
      enter(4)
      write_byte(1, 45)
      wide ? code.wide(0).load(value).op(0x7d) : code.i(0).load(value).op(0x6b)
      code.store(value)
      leave
    end
    code.i(length).op(0x22).u(offset).gc(7).u(BYTES).store(bytes)
    enter(3)
    code.load(bytes).load(offset).i(1).op(0x6b).op(0x22).u(offset)
    wide ? code.load(value).wide(10).op(0x82).op(0xa7) : code.load(value).i(10).op(0x70)
    code.i(48).op(0x6a).gc(14).u(BYTES)
    wide ? code.load(value).wide(10).op(0x80) : code.load(value).i(10).op(0x6e)
    code.op(0x22).u(value)
    code.op(0x50).op(0x45) if wide
    code.op(0x0d).u(0)
    leave
    code.i(1).load(bytes).op(0xd4).load(offset).i(length).load(offset).op(0x6b).op(0x10).u(@write)
  end

  # Fixed notation for the finite, small decimal values in the M1 prelude.
  private def print_decimal : Nil
    magnitude = @frame.reserve(F64)
    digit = @frame.reserve(I32)
    remaining = @frame.reserve(I32)
    code.store(magnitude).load(magnitude).double(0.0).op(0x63)
    enter(4)
    write_byte(1, 45)
    leave
    code.load(magnitude).op(0x99).op(0x22).u(magnitude).op(0xab)
    print_integer(false)
    write_byte(1, 46)
    code.i(15).store(remaining)
    enter(3)
    code.load(magnitude).load(magnitude).op(0x9d).op(0xa1).double(10.0).op(0xa2)
    code.op(0x22).u(magnitude).op(0xab).store(digit)
    code.i(1).load(digit).i(48).op(0x6a).i(1).gc(6).u(BYTES).i(0).i(1).op(0x10).u(@write)
    code.load(remaining).i(1).op(0x6b).op(0x22).u(remaining).i(0).op(0x4b)
    code.load(magnitude).load(digit).op(0xb8).op(0x62).op(0x71).op(0x0d).u(0)
    leave
  end
end
