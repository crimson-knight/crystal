require "./spec_helper"
require "../../../src/compiler/crystal/codegen_wasm_gc/instructions"

private def encoded_instructions(sequence : Crystal::WasmGC::Instructions) : Bytes
  binary = Crystal::WasmGC::Binary.new
  sequence.emit_into(binary)
  binary.bytes
end

# Compile invalid arguments in the caller's width. Narrowing them in the
# fixture would test Crystal's integer conversion instead of this API.
private def check_instruction_call(expression : String) : Nil
  with_tempfile("instruction-call.cr") do |input|
    File.write(input, <<-CRYSTAL)
      require "compiler/crystal/codegen_wasm_gc/instructions"
      Crystal::WasmGC::Instructions.new.#{expression}
      CRYSTAL
    diagnostics = IO::Memory.new
    flags = ["build", "--no-codegen", "--no-color", input]
    status = Process.run("bin/crystal", flags, error: diagnostics)
    raise ArgumentError.new(diagnostics.to_s) unless status.success?
  end
end

describe Crystal::WasmGC::Instructions do
  describe "#depth" do
    it "distinguishes active blocks with identical labels and forgets closed targets" do
      outer = Crystal::WasmGC::Instructions.new.open(2, label: :done)
      inner = outer.open(2, label: :done)
      inner.depth(inner).should eq(0_u32)
      inner.depth(outer).should eq(1_u32)
      branch = inner.open(4)
      branch.depth(outer).should eq(2_u32)
      parent = branch.close.close
      parent.depth(outer).should eq(0_u32)
      expect_raises(ArgumentError, "wasm32-gc branch outside function") { parent.depth(inner) }
    end

    it "resolves a branch after entering and leaving a conditional" do
      outer = Crystal::WasmGC::Instructions.new.open(2, label: :done)
      branch = outer.open(4)
      branch.depth(:done).should eq(1_u32)
      branch.close.depth(:done).should eq(0_u32)
    end

    context "at the boundary" do
      it "addresses the immediately enclosing label at depth zero" do
        Crystal::WasmGC::Instructions.new.depth(:function).should eq(0_u32)
      end
    end

    context "just past the boundary" do
      it "rejects a branch after its block closed" do
        root = Crystal::WasmGC::Instructions.new.open(2, label: :done).close
        expect_raises(ArgumentError, "wasm32-gc missing branch label done") { root.depth(:done) }
      end
    end
  end

  describe "#u" do
    it "appends an unsigned immediate without an opcode" do
      sequence = Crystal::WasmGC::Instructions.new.u(127).u(128)
      encoded_instructions(sequence).should eq(Bytes[0x7f, 0x80, 1])
    end

    context "at the boundary" do
      it "preserves the full index range" do
        sequence = Crystal::WasmGC::Instructions.new.u(0).u(UInt32::MAX)
        encoded_instructions(sequence).should eq(Bytes[0, 255, 255, 255, 255, 15])
      end
    end

    context "just past the boundary" do
      it "rejects an out-of-range or omitted index" do
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("u(-1)") }
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("u(4294967296_u64)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("u") }
      end
    end
  end

  describe "#i" do
    it "preserves the sign bit across the first positive continuation" do
      sequence = Crystal::WasmGC::Instructions.new.i(63).i(64)
      encoded_instructions(sequence).should eq(Bytes[0x41, 63, 0x41, 192, 0])
    end

    context "at the boundary" do
      it "encodes both signed 32-bit endpoints" do
        sequence = Crystal::WasmGC::Instructions.new.i(Int32::MIN).i(Int32::MAX)
        encoded_instructions(sequence).should eq(Bytes[0x41, 128, 128, 128, 128, 120, 0x41, 255, 255, 255, 255, 7])
      end
    end

    context "just past the boundary" do
      it "rejects both adjacent values and a missing operand" do
        expect_raises(ArgumentError, /Int32/) { check_instruction_call("i(-2147483649_i64)") }
        expect_raises(ArgumentError, /Int32/) { check_instruction_call("i(2147483648_i64)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("i") }
      end
    end
  end

  describe "#wide" do
    it "encodes a signed 64-bit immediate at the negative continuation" do
      sequence = Crystal::WasmGC::Instructions.new.wide(-64).wide(-65)
      encoded_instructions(sequence).should eq(Bytes[0x42, 64, 0x42, 191, 127])
    end

    context "at the boundary" do
      it "preserves ten bytes of signed payload at both endpoints" do
        sequence = Crystal::WasmGC::Instructions.new.wide(Int64::MIN).wide(Int64::MAX)
        encoded_instructions(sequence).should eq(Bytes[
          0x42, 128, 128, 128, 128, 128, 128, 128, 128, 128, 127,
          0x42, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0,
        ])
      end
    end

    context "just past the boundary" do
      it "rejects both adjacent values and a missing operand" do
        expect_raises(ArgumentError, /Int64/) { check_instruction_call("wide(-9223372036854775809_i128)") }
        expect_raises(ArgumentError, /Int64/) { check_instruction_call("wide(9223372036854775808_i128)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("wide") }
      end
    end
  end

  describe "#double" do
    it "emits a little-endian f64.const" do
      sequence = Crystal::WasmGC::Instructions.new.double(3.5)
      encoded_instructions(sequence).should eq(Bytes[0x44, 0, 0, 0, 0, 0, 0, 12, 64])
    end

    context "at the boundary" do
      it "preserves both finite limits and negative zero" do
        sequence = Crystal::WasmGC::Instructions.new.double(Float64::MIN).double(Float64::MAX).double(-0.0)
        encoded_instructions(sequence).should eq(Bytes[
          0x44, 255, 255, 255, 255, 255, 255, 239, 255,
          0x44, 255, 255, 255, 255, 255, 255, 239, 127,
          0x44, 0, 0, 0, 0, 0, 0, 0, 128,
        ])
      end
    end

    context "just past the boundary" do
      it "rejects text and a missing operand" do
        expect_raises(ArgumentError, /Float64/) { check_instruction_call(%(double("3.5"))) }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("double") }
      end
    end
  end

  describe "#cast" do
    it "uses a signed heap index at the first sign-bit transition" do
      sequence = Crystal::WasmGC::Instructions.new.cast(63).cast(64)
      encoded_instructions(sequence).should eq(Bytes[0xfb, 0x16, 63, 0xfb, 0x16, 192, 0])
    end

    context "at the boundary" do
      it "encodes concrete type indices through UInt32::MAX as s33" do
        sequence = Crystal::WasmGC::Instructions.new.cast(0).cast(UInt32::MAX)
        encoded_instructions(sequence).should eq(Bytes[0xfb, 0x16, 0, 0xfb, 0x16, 255, 255, 255, 255, 15])
      end
    end

    context "just past the boundary" do
      it "refuses a negative, oversized or missing type index" do
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("cast(-1)") }
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("cast(4294967296_u64)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("cast") }
      end
    end
  end

  describe "#test" do
    it "distinguishes a type test from a cast" do
      sequence = Crystal::WasmGC::Instructions.new.test(64).cast(64)
      encoded_instructions(sequence).should eq(Bytes[0xfb, 0x14, 192, 0, 0xfb, 0x16, 192, 0])
    end

    context "at the boundary" do
      it "keeps the high bit of the largest concrete type index" do
        sequence = Crystal::WasmGC::Instructions.new.test(0).test(UInt32::MAX)
        encoded_instructions(sequence).should eq(Bytes[0xfb, 0x14, 0, 0xfb, 0x14, 255, 255, 255, 255, 15])
      end
    end

    context "just past the boundary" do
      it "refuses a negative, oversized or missing type index" do
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("test(-1)") }
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("test(4294967296_u64)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("test") }
      end
    end
  end

  describe "#store" do
    it "stores and reloads the same local across the first index continuation" do
      sequence = Crystal::WasmGC::Instructions.new.i(42).store(128).load(128)
      encoded_instructions(sequence).should eq(Bytes[0x41, 42, 0x21, 128, 1, 0x20, 128, 1])
    end

    context "at the boundary" do
      it "preserves the first and last encodable local index" do
        sequence = Crystal::WasmGC::Instructions.new.store(0).store(UInt32::MAX)
        encoded_instructions(sequence).should eq(Bytes[0x21, 0, 0x21, 255, 255, 255, 255, 15])
      end
    end

    context "just past the boundary" do
      it "rejects invalid and missing locals" do
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("store(-1)") }
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("store(4294967296_u64)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("store") }
      end
    end
  end

  describe "#emit_into" do
    it "keeps instructions before, within and after nested blocks in order" do
      root = Crystal::WasmGC::Instructions.new.i(7).op(0x1a)
      encoded_instructions(root).should eq(Bytes[0x41, 7, 0x1a])
      outer = root.open(2, label: :done)
      loop_body = outer.open(3, label: :repeat)
      loop_body.depth(:done).should eq(1_u32)
      condition = loop_body.i(1).open(4, label: :choice)
      condition.depth(:done).should eq(2_u32)
      condition.op(0x0c).u(condition.depth(:done)).op(5).op(0x0c).u(condition.depth(:repeat))
      condition.close.should be(loop_body)
      loop_body.depth(:done).should eq(1_u32)
      loop_body.close.should be(outer)
      outer.close.should be(root)
      root.null.op(0x1a)
      encoded_instructions(root).should eq(Bytes[
        0x41, 7, 0x1a, 2, 0x40, 3, 0x40, 0x41, 1, 4, 0x40,
        0x0c, 2, 5, 0x0c, 1, 0x0b, 0x0b, 0x0b, 0xd0, 0x6d, 0x1a,
      ])
    end

    context "at the boundary" do
      it "appends an empty try_table once per emission and retains the caller's prefix" do
        root = Crystal::WasmGC::Instructions.new
        encoded_instructions(root).should be_empty
        root.open(0x1f).u(0).close
        binary = Crystal::WasmGC::Binary.new
        binary.op(1)
        root.emit_into(binary)
        binary.bytes.should eq(Bytes[1, 0x1f, 0x40, 0, 0x0b])
        root.emit_into(binary)
        binary.bytes.should eq(Bytes[1, 0x1f, 0x40, 0, 0x0b, 0x1f, 0x40, 0, 0x0b])
      end
    end

    context "just past the boundary" do
      it "rejects an unmatched end and a branch to a closed label without mutating output" do
        root = Crystal::WasmGC::Instructions.new
        root.open(2, label: :done).close
        expect_raises(ArgumentError, "wasm32-gc unmatched end") { root.close }
        expect_raises(ArgumentError, "wasm32-gc missing branch label done") { root.depth(:done) }
        encoded_instructions(root).should eq(Bytes[2, 0x40, 0x0b])
      end

      it "requires a destination" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("emit_into") }
      end
    end
  end
end

describe "Crystal::WasmGC::Frame" do
  before_each { require_wasm_gc_tools }

  describe "#slot" do
    it "keeps the first local separate from method parameters" do
      run_managed_source(<<-CRYSTAL).should eq("42\n7\n")
        def save(first : UInt8, second : UInt8) : Nil
          saved = first
          first = second
          puts first
          puts saved
        end
        save(7_u8, 42_u8)
        CRYSTAL
    end

    context "at the boundary" do
      it "reuses the original slot on reassignment after a second local was reserved" do
        run_managed_source(<<-CRYSTAL).should eq("0\n255\n0\n")
          value = 0_u8
          saved = value
          puts value
          value = 255_u8
          puts value
          puts saved
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "refuses a reference to an unbound source name" do
        expect_raises(ManagedCompilationError, /^Error: undefined local variable or method 'missing_local' for top-level$/m) do
          compile_refusal("puts missing_local")
        end
      end
    end
  end
end

describe Crystal::WasmGC::Instructions do
  describe "#single" do
    it "preserves negative zero in little-endian order" do
      encoded_instructions(Crystal::WasmGC::Instructions.new.single(-0.0_f32)).should eq(Bytes[0x43, 0, 0, 0, 128])
    end

    context "at the boundary" do
      it "represents the largest finite value and the next encoding, infinity" do
        sequence = Crystal::WasmGC::Instructions.new.single(Float32::MAX).single(Float32::INFINITY)
        encoded_instructions(sequence).should eq(Bytes[0x43, 255, 255, 127, 127, 0x43, 0, 0, 128, 127])
      end
    end

    context "just past the boundary" do
      it "rejects a missing or wider argument" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_instruction_call("single") }
        expect_raises(ArgumentError, /Float32/) { check_instruction_call("single(Float64::MAX)") }
      end
    end
  end

  describe "#open" do
    it "encodes nullable heap types across the signed LEB boundary" do
      root = Crystal::WasmGC::Instructions.new
      root.open(2, Crystal::WasmGC::HeapRef.new(63_u32, false)).close
      root.open(2, Crystal::WasmGC::HeapRef.new(64_u32)).close
      encoded_instructions(root).should eq(Bytes[2, 0x64, 63, 11, 2, 0x63, 192, 0, 11])
    end

    context "at the boundary" do
      it "preserves the entire unsigned heap index in signed LEB33" do
        root = Crystal::WasmGC::Instructions.new
        root.open(2, Crystal::WasmGC::HeapRef.new(UInt32::MAX)).close
        encoded_instructions(root).should eq(Bytes[2, 0x63, 255, 255, 255, 255, 15, 11])
      end
    end

    context "just past the boundary" do
      it "refuses an index outside UInt32" do
        expect_raises(ArgumentError, /UInt32/) { check_instruction_call("open(2, Crystal::WasmGC::HeapRef.new(4294967296_u64))") }
      end
    end
  end
end
