require "./spec_helper"
require "../../../src/compiler/crystal/codegen_wasm_gc/wat_printer"

describe Crystal::WasmGC::WatPrinter do
  before_each { require_wasm_gc_tools(node: false) }

  describe ".print" do
    it "disassembles a module with a named export" do
      binary = Bytes[
        0, 97, 115, 109, 1, 0, 0, 0,
        1, 4, 1, 0x60, 0, 0,
        3, 2, 1, 0,
        7, 5, 1, 1, 0x66, 0, 0,
        10, 4, 1, 2, 0, 0x0b,
      ]
      Crystal::WasmGC::WatPrinter.print(binary).should contain(%(export "f"))
    end

    context "at the boundary" do
      it "prints the eight-byte empty module" do
        binary = Bytes[0, 97, 115, 109, 1, 0, 0, 0]
        Crystal::WasmGC::WatPrinter.print(binary).should contain("(module")
      end
    end

    context "just past the boundary" do
      it "rejects a truncated version" do
        expect_raises(ArgumentError, /Cannot print invalid WasmGC module/) do
          Crystal::WasmGC::WatPrinter.print(Bytes[0, 97, 115, 109, 1, 0, 0])
        end
      end

      it "rejects a missing type vector" do
        expect_raises(ArgumentError, /Cannot print invalid WasmGC module/) do
          Crystal::WasmGC::WatPrinter.print(Bytes[0, 97, 115, 109, 1, 0, 0, 0, 1, 1, 1])
        end
      end
    end
  end
end
