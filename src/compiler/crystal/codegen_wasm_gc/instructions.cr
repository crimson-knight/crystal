# crystal: strict
require "./binary"

module Crystal::WasmGC
  # A structured instruction list. Flat runs surround nested blocks, loops,
  # conditionals and try tables. Branches resolve against the enclosing list.
  class Instructions
    @run = Binary.new
    @parts = [] of Binary | Instructions

    def initialize(@parent : Instructions? = nil, @label : Symbol = :function)
    end

    # Appends an instruction opcode.
    def op(opcode : UInt8) : self
      @run.byte(opcode)
      self
    end

    # Appends an unsigned index.
    def u(index : UInt32) : self
      @run.unsigned(index)
      self
    end

    # Emits a GC instruction with its subopcode.
    def gc(opcode : UInt32) : self
      @run.gc(opcode)
      self
    end

    # Emits a signed i32 constant.
    def i(value : Int32) : self
      op(0x41)
      @run.signed(value)
      self
    end

    # Emits a signed i64 constant.
    def wide(value : Int64) : self
      op(0x42)
      @run.signed64(value)
      self
    end

    # Emits an IEEE 754 single.
    def single(value : Float32) : self
      op(0x43)
      bytes = uninitialized UInt8[4]
      IO::ByteFormat::LittleEndian.encode(value, bytes.to_slice)
      @run.raw(bytes.to_slice)
      self
    end

    # Emits an IEEE 754 double.
    def double(value : Float64) : self
      op(0x44)
      @run.float64(value)
      self
    end

    # Emits a reference cast with a signed heap type index.
    def cast(index : UInt32, nullable : Bool = false) : self
      gc(nullable ? 0x17_u32 : 0x16_u32)
      @run.signed64(index.to_i64)
      self
    end

    # Emits a runtime type test.
    def test(index : UInt32) : self
      gc(0x14)
      @run.signed64(index.to_i64)
      self
    end

    # Emits a null eqref.
    def null : self
      op(0xd0).op(0x6d)
    end

    # Reads a local.
    def load(index : UInt32) : self
      op(0x20).u(index)
    end

    # Stores a local.
    def store(index : UInt32) : self
      op(0x21).u(index)
    end

    # Starts a nested instruction sequence, retaining its label until end.
    def open(opcode : UInt8, result : Storage = 0x40_u8, label : Symbol = :nested) : Instructions
      op(opcode)
      if result.is_a?(HeapRef)
        @run.heap_type(result)
      else
        op(result)
      end
      child = Instructions.new(self, label)
      @parts << @run << child
      @run = Binary.new
      child
    end

    # Ends a structured instruction and resumes its parent.
    def close : Instructions
      parent = @parent || raise ArgumentError.new("wasm32-gc unmatched end")
      op(0x0b)
      parent
    end

    # Computes a relative branch depth, including enclosing conditionals.
    def depth(target : Symbol) : UInt32
      return 0_u32 if target == @label
      parent = @parent || raise ArgumentError.new("wasm32-gc missing branch label #{target}")
      parent.depth(target) + 1_u32
    end

    # A nonlocal exit can cross another block with the same symbolic label.
    def depth(target : Instructions) : UInt32
      return 0_u32 if same?(target)
      parent = @parent || raise ArgumentError.new("wasm32-gc branch outside function")
      parent.depth(target) + 1_u32
    end

    # Appends all nested sequences in execution order.
    def emit_into(binary : Binary) : Nil
      @parts.each do |part|
        if part.is_a?(Binary)
          binary.raw(part.bytes)
        else
          part.emit_into(binary)
        end
      end
      binary.raw(@run.bytes)
    end
  end
end
