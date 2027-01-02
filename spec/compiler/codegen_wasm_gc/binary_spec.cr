require "spec"
require "../../support/tempfile"

require "../../../src/compiler/crystal/codegen_wasm_gc/binary"

# Compiles invalid calls in their original widths against the real writer.
private def check_binary_call(expression : String) : Nil
  with_tempfile("invalid-binary.cr") do |path|
    File.write(path, <<-CRYSTAL)
      module Crystal::WasmGC
      end
      require "compiler/crystal/codegen_wasm_gc/binary"
      Crystal::WasmGC::Binary.new.#{expression}
      CRYSTAL
    diagnostics = IO::Memory.new
    status = Process.run("bin/crystal", ["build", "--no-codegen", "--no-color", path], error: diagnostics)
    raise ArgumentError.new(diagnostics.to_s) unless status.success?
  end
end

describe Crystal::WasmGC::Binary do
  describe "#unsigned" do
    it "encodes unsigned bytes" do
      binary = Crystal::WasmGC::Binary.new
      binary.unsigned(42)
      binary.bytes.should eq(Bytes[42])
    end

    context "at the boundary" do
      it "writes the last single-byte value" do
        binary = Crystal::WasmGC::Binary.new
        binary.unsigned(0)
        binary.unsigned(127)
        binary.bytes.should eq(Bytes[0, 127])
      end
    end

    context "just past the boundary" do
      it "rejects input outside the parameter type" do
        expect_raises(ArgumentError, /UInt32/) { check_binary_call("unsigned(4294967296_u64)") }
        expect_raises(ArgumentError, /UInt32/) { check_binary_call("unsigned(-1)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("unsigned") }
      end

      it "writes the first continuation and the u32 limit" do
        binary = Crystal::WasmGC::Binary.new
        binary.unsigned(128)
        binary.unsigned(UInt32::MAX)
        binary.bytes.should eq(Bytes[128, 1, 255, 255, 255, 255, 15])
      end
    end
  end

  describe "#length_constant" do
    it "encodes length constant bytes" do
      binary = Crystal::WasmGC::Binary.new
      binary.length_constant(0_u32)
      binary.bytes.should eq(Bytes[0x41, 0])
      binary.length_constant(1)
      binary.bytes.should eq(Bytes[0x41, 0, 0x41, 1])
    end

    context "at the boundary" do
      it "writes the largest single-byte positive length" do
        binary = Crystal::WasmGC::Binary.new
        binary.length_constant(63)
        binary.bytes.should eq(Bytes[0x41, 63])
      end
    end

    context "just past the boundary" do
      it "rejects input outside the parameter type" do
        expect_raises(ArgumentError, /UInt32/) { check_binary_call("length_constant(-1)") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("length_constant()") }
      end

      it "preserves the positive sign of the length" do
        binary = Crystal::WasmGC::Binary.new
        binary.length_constant(64)
        binary.bytes.should eq(Bytes[0x41, 192, 0])
      end
    end
  end

  describe "#section" do
    it "encodes section bytes" do
      binary = Crystal::WasmGC::Binary.new
      binary.section(1) { |part| part.raw(Bytes[0]) }
      binary.bytes.should eq(Bytes[1, 1, 0])
    end

    context "at the boundary" do
      it "publishes the full payload after its size" do
        binary = Crystal::WasmGC::Binary.new
        binary.section(1) do |types|
          types.raw(Bytes[1, 0x5e, 0x78, 1])
          binary.bytes.should be_empty
        end
        binary.bytes.should eq(Bytes[1, 4, 1, 0x5e, 0x78, 1])
      end

      it "writes a 127-byte payload with a single-byte size" do
        binary = Crystal::WasmGC::Binary.new
        payload = Bytes.new(127, 1_u8)

        binary.section(1) do |types|
          types.raw(payload)
          binary.bytes.should be_empty
        end

        binary.bytes.should eq(Bytes[1, 127] + payload)
      end
    end

    context "just past the boundary" do
      it "writes a 128-byte payload with a two-byte size" do
        binary = Crystal::WasmGC::Binary.new
        payload = Bytes.new(128, 1_u8)

        binary.section(1) do |types|
          types.raw(payload)
          binary.bytes.should be_empty
        end

        binary.bytes.should eq(Bytes[1, 128, 1] + payload)
      end
    end
  end

  describe "#vector" do
    it "encodes vector bytes" do
      binary = Crystal::WasmGC::Binary.new
      binary.vector(Bytes[42, 255])
      binary.bytes.should eq(Bytes[2, 42, 255])
    end

    context "at the boundary" do
      it "writes an empty byte vector" do
        binary = Crystal::WasmGC::Binary.new
        binary.vector(Bytes.empty)
        binary.bytes.should eq(Bytes[0])
      end
    end

    context "just past the boundary" do
      it "rejects input outside the parameter type" do
        expect_raises(ArgumentError, /Slice|Bytes/) { check_binary_call("vector(nil)") }
      end

      it "keeps empty and nonempty byte vectors distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.vector(Bytes.empty)
        binary.vector(Bytes[0])
        binary.bytes.should eq(Bytes[0, 1, 0])
      end
    end
  end

  describe "#raw" do
    it "encodes raw bytes" do
      binary = Crystal::WasmGC::Binary.new
      binary.raw(Bytes[42])
      binary.bytes.should eq(Bytes[42])
    end

    context "at the boundary" do
      it "writes an empty byte sequence" do
        binary = Crystal::WasmGC::Binary.new
        binary.raw(Bytes.empty)
        binary.bytes.should be_empty
      end
    end

    context "just past the boundary" do
      it "rejects input outside the parameter type" do
        expect_raises(ArgumentError, /Slice|Bytes/) { check_binary_call("raw(nil)") }
      end

      it "writes a single byte" do
        binary = Crystal::WasmGC::Binary.new
        binary.raw(Bytes[1])
        binary.bytes.should eq(Bytes[1])
      end

      it "appends bytes verbatim" do
        binary = Crystal::WasmGC::Binary.new
        binary.raw(Bytes[0, 255])
        binary.raw(Bytes[1])
        binary.bytes.should eq(Bytes[0, 255, 1])
      end
    end
  end

  describe "#byte" do
    it "encodes 0xab exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.byte(0xab)
      binary.bytes.should eq(Bytes[0xab])
    end

    context "at the boundary" do
      it "keeps 0 and 255 distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.byte(0)
        binary.byte(255)
        binary.bytes.should eq(Bytes[0, 255])
      end
    end

    context "just past the boundary" do
      it "rejects invalid UInt8 input" do
        expect_raises(ArgumentError, /UInt8/) { check_binary_call("byte(256_u16)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("byte") }
      end
    end
  end

  describe "#op" do
    it "encodes 0x41 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.op(0x41)
      binary.bytes.should eq(Bytes[0x41])
    end

    context "at the boundary" do
      it "keeps 0 and 255 distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.op(0)
        binary.op(255)
        binary.bytes.should eq(Bytes[0, 255])
      end
    end

    context "just past the boundary" do
      it "rejects invalid UInt8 input" do
        expect_raises(ArgumentError, /UInt8/) { check_binary_call("op(256_u16)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("op") }
      end
    end
  end

  describe "#gc" do
    it "encodes 13 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.gc(13)
      binary.bytes.should eq(Bytes[0xfb, 13])
    end

    context "at the boundary" do
      it "keeps 127 and 128 distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.gc(127)
        binary.gc(128)
        binary.bytes.should eq(Bytes[0xfb, 127, 0xfb, 128, 1])
      end
    end

    context "just past the boundary" do
      it "rejects invalid UInt32 input" do
        expect_raises(ArgumentError, /UInt32/) { check_binary_call("gc(4294967296_u64)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("gc") }
      end
    end
  end

  describe "#signed" do
    it "encodes -1 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.signed(-1)
      binary.bytes.should eq(Bytes[0x7f])
    end

    context "at the boundary" do
      it "keeps Int32::MIN and Int32::MAX distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.signed(Int32::MIN)
        binary.signed(Int32::MAX)
        binary.bytes.should eq(Bytes[128, 128, 128, 128, 120, 255, 255, 255, 255, 7])
      end
    end

    context "just past the boundary" do
      it "rejects invalid Int32 input" do
        expect_raises(ArgumentError, /Int32/) { check_binary_call("signed(2147483648_i64)") }
        expect_raises(ArgumentError, /Int32/) { check_binary_call("signed(-2147483649_i64)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("signed") }
      end
    end
  end

  describe "#signed64" do
    it "encodes -65 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.signed64(-65)
      binary.bytes.should eq(Bytes[0xbf, 0x7f])
    end

    context "at the boundary" do
      it "keeps Int64::MIN and Int64::MAX distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.signed64(Int64::MIN)
        binary.signed64(Int64::MAX)
        binary.bytes.should eq(Bytes[128, 128, 128, 128, 128, 128, 128, 128, 128, 127, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0])
      end
    end

    context "just past the boundary" do
      it "rejects invalid Int64 input" do
        expect_raises(ArgumentError, /Int64/) { check_binary_call("signed64(9223372036854775808_i128)") }
        expect_raises(ArgumentError, /Int64/) { check_binary_call("signed64(-9223372036854775809_i128)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("signed64") }
      end
    end
  end

  describe "#unsigned64" do
    it "encodes 624485 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.unsigned64(624485)
      binary.bytes.should eq(Bytes[0xe5, 0x8e, 0x26])
    end

    context "at the boundary" do
      it "keeps UInt64::MIN and UInt64::MAX distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.unsigned64(UInt64::MIN)
        binary.unsigned64(UInt64::MAX)
        binary.bytes.should eq(Bytes[0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 1])
      end
    end

    context "just past the boundary" do
      it "rejects invalid UInt64 input" do
        expect_raises(ArgumentError, /UInt64/) { check_binary_call("unsigned64(18446744073709551616_u128)") }
        expect_raises(ArgumentError, /UInt64/) { check_binary_call("unsigned64(-1)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("unsigned64") }
      end
    end
  end

  describe "#float64" do
    it "encodes 1.0 exactly" do
      binary = Crystal::WasmGC::Binary.new
      binary.float64(1.0)
      binary.bytes.should eq(Bytes[0, 0, 0, 0, 0, 0, 0xf0, 0x3f])
    end

    context "at the boundary" do
      it "keeps -0.0 and Float64::MAX distinct" do
        binary = Crystal::WasmGC::Binary.new
        binary.float64(-0.0)
        binary.float64(Float64::MAX)
        binary.bytes.should eq(Bytes[0, 0, 0, 0, 0, 0, 0, 0x80, 255, 255, 255, 255, 255, 255, 0xef, 0x7f])
      end
    end

    context "just past the boundary" do
      it "rejects invalid Float64 input" do
        expect_raises(ArgumentError, /Float64/) { check_binary_call("float64(nil)") }
      end

      it "rejects a missing value" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("float64") }
      end
    end
  end

  it "changes signed LEB width on the sign-bit transition in either direction" do
    binary = Crystal::WasmGC::Binary.new
    binary.signed(-65)
    binary.signed(-64)
    binary.signed(63)
    binary.signed(64)
    binary.bytes.should eq(Bytes[0xbf, 0x7f, 0x40, 0x3f, 0xc0, 0])
  end

  it "leaves previously emitted bytes intact when a length exceeds the slice limit" do
    binary = Crystal::WasmGC::Binary.new
    binary.length_constant(0x7fff_ffff_u32)
    expect_raises(ArgumentError, "WasmGC length exceeds Int32::MAX") { binary.length_constant(0x8000_0000_u32) }
    binary.bytes.should eq(Bytes[0x41, 255, 255, 255, 255, 7])
  end
end

describe Crystal::WasmGC::Binary do
  describe "#heap_type" do
    it "distinguishes the same concrete heap type with and without null" do
      binary = Crystal::WasmGC::Binary.new
      binary.heap_type(Crystal::WasmGC::HeapRef.new(0_u32))
      binary.bytes.should eq(Bytes[0x63, 0])
      binary.heap_type(Crystal::WasmGC::HeapRef.new(0_u32, false))
      binary.bytes.should eq(Bytes[0x63, 0, 0x64, 0])
    end

    context "at the boundary" do
      it "emits the largest legal heap index" do
        binary = Crystal::WasmGC::Binary.new
        binary.heap_type(Crystal::WasmGC::HeapRef.new(UInt32::MAX))
        binary.bytes.should eq(Bytes[0x63, 255, 255, 255, 255, 15])
      end
    end

    context "just past the boundary" do
      it "rejects an out-of-range index before emitting bytes" do
        expect_raises(ArgumentError, /UInt32/) { check_binary_call("heap_type(Crystal::WasmGC::HeapRef.new(4294967296_u64))") }
        expect_raises(ArgumentError, /wrong number of arguments/) { check_binary_call("heap_type") }
      end
    end
  end
end
