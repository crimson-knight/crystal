# crystal: strict

class Crystal::WasmGC::Lowering
  private def number(node : NumberLiteral) : Nil
    type = node.type
    box_header(type)
    if type == @program.float64
      code.double(node.value.to_f64)
    elsif type.is_a?(IntegerType) && type.bits <= 32
      code.i(node.integer_value.to_i32!)
    else
      node.raise "wasm32-gc unsupported number #{type}"
    end
    construct(type)
  end

  private def arithmetic(node : Call, target : Def, receiver : UInt32, argument : UInt32) : Nil
    type = target.owner
    operation = target.name
    box_header(node.type)
    if type == @program.float64
      code.load(receiver)
      field(type, "@value")
      code.load(argument)
      field(type, "@value")
      case operation
      when "+"  then code.op(0xa0)
      when "-"  then code.op(0xa1)
      when "*"  then code.op(0xa2)
      when "/"  then code.op(0xa3)
      when "==" then code.op(0x61)
      when "!=" then code.op(0x62)
      when "<"  then code.op(0x63)
      when ">"  then code.op(0x64)
      when "<=" then code.op(0x65)
      when ">=" then code.op(0x66)
      else           node.raise "wasm32-gc unsupported Float64 operator #{operation}"
      end
    elsif type.is_a?(IntegerType)
      signed = type.kind.signed_int?
      checked = operation == "+" || operation == "-" || operation == "*"
      code.load(receiver)
      field(type, "@value")
      code.op(signed ? 0xac_u8 : 0xad_u8) if checked
      code.load(argument)
      field(target.args.first.type, "@value")
      code.op(signed ? 0xac_u8 : 0xad_u8) if checked
      case operation
      when "+"  then code.op(0x7c)
      when "-"  then code.op(0x7d)
      when "*"  then code.op(0x7e)
      when "==" then code.op(0x46)
      when "!=" then code.op(0x47)
      when "<"  then code.op(signed ? 0x48_u8 : 0x49_u8)
      when ">"  then code.op(signed ? 0x4a_u8 : 0x4b_u8)
      when "<=" then code.op(signed ? 0x4c_u8 : 0x4d_u8)
      when ">=" then code.op(signed ? 0x4e_u8 : 0x4f_u8)
      else           node.raise "wasm32-gc unsupported integer operator #{operation}"
      end
      check_range(node.type) if checked
    else
      node.raise "wasm32-gc unsupported #{type} operator #{operation}"
    end
    construct(node.type)
  end

  # The product of two UInt32 values fits in 64 unsigned bits. An unsigned
  # comparison also catches subtraction that wrapped past zero.
  private def check_range(type : Type) : Nil
    value = @frame.reserve(I64)
    code.store(value)
    if type == @program.int32
      code.load(value).wide(-2147483648_i64).op(0x53)
      code.load(value).wide(2147483647_i64).op(0x55).op(0x72)
    else
      maximum = case type
                when @program.uint8  then 255_i64
                when @program.uint16 then 65535_i64
                when @program.uint32 then 4294967295_i64
                else                      raise CompilerError.new("wasm32-gc cannot check #{type}")
                end
      code.load(value).wide(maximum).op(0x56)
    end
    enter(4)
    error_type = @program.lookup_type(Path.global("OverflowError"))
    box_header(error_type)
    string("Arithmetic overflow")
    construct(error_type)
    code.op(8).u(@exception_tag)
    leave
    code.load(value).op(0xa7)
  end

  private def print_value(type : Type, argument : UInt32) : Nil
    code.load(argument)
    if type == @program.string
      write_string(1)
    else
      field(type, "@value")
      if type == @program.float64
        print_decimal
      else
        print_integer(type == @program.int32)
      end
      write_byte(1, 10)
    end
  end

  # Formats the magnitude from the end of a ten-byte managed buffer. Unsigned
  # division handles the magnitude of Int32::MIN without signed overflow.
  private def print_integer(signed : Bool) : Nil
    value = @frame.reserve(I32)
    bytes = @frame.reserve
    offset = @frame.reserve(I32)
    code.store(value)
    if signed
      code.load(value).i(0).op(0x48)
      enter(4)
      write_byte(1, 45)
      code.i(0).load(value).op(0x6b).store(value)
      leave
    end
    code.i(10).op(0x22).u(offset).gc(7).u(BYTES).store(bytes)
    enter(3)
    code.load(bytes).cast(BYTES).load(offset).i(1).op(0x6b).op(0x22).u(offset)
    code.load(value).i(10).op(0x70).i(48).op(0x6a).gc(14).u(BYTES)
    code.load(value).i(10).op(0x6e).op(0x22).u(value).op(0x0d).u(0)
    leave
    code.i(1).load(bytes).cast(BYTES).load(offset).i(10).load(offset).op(0x6b).op(0x10).u(@write)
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
