# crystal: strict
require "./binary"

# Assembles WebAssembly GC instruction sequences.
module Crystal::WasmGC
  # Interleaves flat instruction runs and nested control structures.
  # Branches can name a surrounding sequence by identity, so nested blocks
  # with the same label still have distinct destinations.
  class Instructions
    @run = Binary.new
    @parts = [] of Binary | Instructions

    # Starts an empty sequence with an optional parent and a branch label.
    def initialize(@parent : Instructions? = nil, @label : Symbol = :function)
    end

    # Appends a one-byte opcode and returns this sequence.
    def op(opcode : UInt8) : self
      @run.byte(opcode)
      self
    end

    # Appends an unsigned 32-bit immediate in LEB128 and returns this sequence.
    def u(index : UInt32) : self
      @run.unsigned(index)
      self
    end

    # Appends the GC prefix and a u32 subopcode and returns this sequence.
    def gc(opcode : UInt32) : self
      @run.gc(opcode)
      self
    end

    # Appends an i32 constant with a signed immediate and returns this sequence.
    def i(value : Int32) : self
      op(0x41)
      @run.signed(value)
      self
    end

    # Appends an i64 constant with a signed immediate and returns this sequence.
    def wide(value : Int64) : self
      op(0x42)
      @run.signed64(value)
      self
    end

    # Appends a binary32 constant and returns this sequence.
    def single(value : Float32) : self
      op(0x43)
      bytes = uninitialized UInt8[4]
      IO::ByteFormat::LittleEndian.encode(value, bytes.to_slice)
      @run.raw(bytes.to_slice)
      self
    end

    # Appends a binary64 constant and returns this sequence.
    def double(value : Float64) : self
      op(0x44)
      @run.float64(value)
      self
    end

    # Appends a cast to the zero-based heap type index and returns this sequence.
    # Allows null values when *nullable* is true.
    def cast(index : UInt32, nullable : Bool = false) : self
      gc(nullable ? 0x17_u32 : 0x16_u32)
      @run.signed64(index.to_i64)
      self
    end

    # Appends a reference test for the zero-based heap type index and returns this sequence.
    def test(index : UInt32) : self
      gc(0x14)
      @run.signed64(index.to_i64)
      self
    end

    # Appends a null eqref and returns this sequence.
    def null : self
      op(0xd0).op(0x6d)
    end

    # Appends a read of the zero-based local index and returns this sequence.
    def load(index : UInt32) : self
      op(0x20).u(index)
    end

    # Appends a write to the zero-based local index and returns this sequence.
    def store(index : UInt32) : self
      op(0x21).u(index)
    end

    # Starts a block with a one-byte opcode and result type and returns its child sequence.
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

    # Ends this sequence and returns its parent. Raises `ArgumentError` at the function root.
    def close : Instructions
      parent = @parent || raise ArgumentError.new("wasm32-gc unmatched end")
      op(0x0b)
      parent
    end

    # Returns the number of enclosing levels to the nearest matching label,
    # starting at zero. Raises `ArgumentError` if the label is absent.
    def depth(target : Symbol) : UInt32
      return 0_u32 if target == @label
      parent = @parent || raise ArgumentError.new("wasm32-gc missing branch label #{target}")
      parent.depth(target) + 1_u32
    end

    # Returns the branch depth in levels to this exact target, starting at zero.
    # Raises `ArgumentError` if the target lies outside the enclosing sequences.
    def depth(target : Instructions) : UInt32
      return 0_u32 if same?(target)
      parent = @parent || raise ArgumentError.new("wasm32-gc branch outside function")
      parent.depth(target) + 1_u32
    end

    # Appends all instruction bytes to *binary* in execution order.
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
