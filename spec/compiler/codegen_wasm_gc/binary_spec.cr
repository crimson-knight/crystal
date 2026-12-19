require "spec"
require "../../support/tempfile"

module Crystal::WasmGC
end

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
      binary.length_constant(1)
      binary.bytes.should eq(Bytes[0x41, 1])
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
end
