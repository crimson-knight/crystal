require "./spec_helper"
require "../../../src/compiler/crystal/codegen_wasm_gc/module_builder"
require "../../../src/compiler/crystal/codegen_wasm_gc/wat_printer"

private alias Storage = Crystal::WasmGC::Storage

private def empty_wasm_signature(builder : Crystal::WasmGC::ModuleBuilder) : UInt32
  builder.add_signature([] of Storage, [] of Storage)
end

private def empty_wasm_function(builder : Crystal::WasmGC::ModuleBuilder) : UInt32
  builder.add_function("empty", empty_wasm_signature(builder), [] of Storage, Crystal::WasmGC::Binary.new)
end

private def check_missing_wasm_data : Nil
  with_tempfile("missing-segment.cr") do |path|
    File.write(path, <<-CRYSTAL)
      require "compiler/crystal/codegen_wasm_gc/module_builder"
      Crystal::WasmGC::ModuleBuilder.new.add_data
      CRYSTAL
    diagnostics = IO::Memory.new
    status = Process.run("bin/crystal", ["build", "--no-codegen", "--no-color", path], error: diagnostics)
    raise ArgumentError.new(diagnostics.to_s) unless status.success?
  end
end

describe Crystal::WasmGC::ModuleBuilder do
  describe "#add_array" do
    it "writes one recursion group containing one packed, mutable array" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_array(0x78_u8).should eq(0_u32)
      builder.encode.should eq(Bytes[0, 97, 115, 109, 1, 0, 0, 0, 1, 6, 1, 0x4e, 1, 0x5e, 0x78, 1])
    end

    context "at the boundary" do
      it "accepts both packed storage types" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_array(0x77_u8).should eq(0_u32)
        builder.add_array(0x78_u8).should eq(1_u32)
      end
    end

    context "just past the boundary" do
      it "refuses a reserved storage code before reserving a type" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, "Invalid WasmGC value type 121") { builder.add_array(0x79_u8) }
        builder.add_array(0x78_u8).should eq(0_u32)
      end
    end
  end

  describe "#add_struct" do
    it "places the parent first and appends fields" do
      require_wasm_gc_tools(node: false)
      builder = Crystal::WasmGC::ModuleBuilder.new
      parent = builder.add_struct(nil, [0x7f_u8] of Storage)
      child = builder.add_struct(parent, [0x7f_u8, 0x6d_u8] of Storage)
      child.should eq(1_u32)
      # Allocate a child and read its first field through the parent. This also
      # keeps both types reachable when Binaryen prints the module.
      signature = builder.add_signature([] of Storage, [0x7f_u8] of Storage)
      body = Crystal::WasmGC::Binary.new
      body.raw(Bytes[0x41, 1, 0xd0, 0x6d])
      body.gc(0)
      body.unsigned(child)
      body.gc(2)
      body.unsigned(parent)
      body.unsigned(0)
      index = builder.add_function("read", signature, [] of Storage, body)
      builder.add_export("read", index)
      wat = Crystal::WasmGC::WatPrinter.print(builder.encode)
      wat.should contain("(struct")
      wat.should contain("(sub (struct (field (mut i32)))")
      wat.should contain("(sub $0 (struct (field (mut i32)) (field (mut eqref)))")
      wat.should contain("struct.new")
      wat.should contain("struct.get")
    end

    context "at the boundary" do
      it "accepts a fieldless root without an artificial type id" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_struct(nil, [] of Storage).should eq(0_u32)
      end

      it "accepts an exact parent prefix and snapshots the definition" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        fields = [0x7f_u8] of Storage
        parent = builder.add_struct(nil, fields)
        fields << 0x6d_u8
        builder.add_struct(parent, [0x7f_u8] of Storage).should eq(1_u32)
      end
    end

    context "just past the boundary" do
      it "rejects a missing parent and changed inherited field" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, /Unknown WasmGC parent/) { builder.add_struct(0_u32, [0x7f_u8] of Storage) }
        parent = builder.add_struct(nil, [0x7f_u8, 0x6d_u8] of Storage)
        expect_raises(ArgumentError, /inherited field 1/) { builder.add_struct(parent, [0x7f_u8, 0x7e_u8] of Storage) }
        builder.add_struct(parent, [0x7f_u8, 0x6d_u8] of Storage).should eq(1_u32)
      end
    end
  end

  describe "#add_signature" do
    it "uses one type index space for functions and data types" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_array(0x78_u8)
      builder.add_signature([0x64_u8, 0x7f_u8] of Storage, [0x7f_u8] of Storage).should eq(1_u32)
    end

    context "at the boundary" do
      it "allows zero parameters and results" do
        empty_wasm_signature(Crystal::WasmGC::ModuleBuilder.new).should eq(0_u32)
      end
    end

    context "just past the boundary" do
      it "refuses a host reference until type zero is the packed byte array" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, /byte array at index zero/) do
          builder.add_signature([0x64_u8] of Storage, [] of Storage)
        end
        builder.add_array(0x78_u8).should eq(0_u32)
        builder.add_signature([0x64_u8] of Storage, [] of Storage).should eq(1_u32)
      end
    end
  end

  describe "#add_import" do
    it "allocates imported function indices from zero" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_import("host", "first", empty_wasm_signature(builder)).should eq(0_u32)
    end

    context "at the boundary" do
      it "assigns the next index to the first local function" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_import("host", "first", empty_wasm_signature(builder))
        empty_wasm_function(builder).should eq(1_u32)
      end
    end

    context "just past the boundary" do
      it "keeps earlier indices stable when a late import is refused" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        first = empty_wasm_function(builder)
        expect_raises(ArgumentError, /imports must precede/) { builder.add_import("host", "late", 0) }
        builder.add_export("first", first)
        empty_wasm_function(builder).should eq(1_u32)
      end
    end
  end

  describe "#add_function" do
    it "retains the body and locals across recursive index assignment" do
      require_wasm_gc_tools(node: false)
      builder = Crystal::WasmGC::ModuleBuilder.new
      body = Crystal::WasmGC::Binary.new
      locals = [] of Storage
      index = builder.add_function("recursive", empty_wasm_signature(builder), locals, body)
      before = builder.encode
      locals << 0x7f_u8
      body.raw(Bytes[0x20, 0, 0x04, 0x40, 0x10])
      body.unsigned(index)
      body.op(0x0b)
      builder.encode.should_not eq(before)
      Crystal::WasmGC::WatPrinter.print(builder.encode).should contain("call")
    end

    context "at the boundary" do
      it "supports a body with no locals and no instructions" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        empty_wasm_function(builder).should eq(0_u32)
      end
    end

    context "just past the boundary" do
      it "refuses an array index as a function signature" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        signature = builder.add_array(0x78_u8)
        expect_raises(ArgumentError, /Unknown WasmGC signature 0/) do
          builder.add_function("bad", signature, [] of Storage, Crystal::WasmGC::Binary.new)
        end
        empty_wasm_function(builder).should eq(0_u32)
      end
    end
  end

  describe "#add_export" do
    it "exports an existing function by name" do
      require_wasm_gc_tools(node: false)
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_export("_start", empty_wasm_function(builder))
      Crystal::WasmGC::WatPrinter.print(builder.encode).should contain(%(export "_start"))
    end

    context "at the boundary" do
      it "allows distinct names to alias the same last function" do
        require_wasm_gc_tools(node: false)
        builder = Crystal::WasmGC::ModuleBuilder.new
        index = empty_wasm_function(builder)
        builder.add_export("a", index)
        builder.add_export("b", index)
        Crystal::WasmGC::WatPrinter.print(builder.encode).should contain(%(export "b"))
      end
    end

    context "just past the boundary" do
      it "rejects a missing function and a duplicate export before changing the module" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_export("run", empty_wasm_function(builder))
        before = builder.encode
        expect_raises(ArgumentError, /Unknown WasmGC function 1/) { builder.add_export("x", 1) }
        expect_raises(ArgumentError, /Duplicate WasmGC export run/) { builder.add_export("run", 0) }
        builder.encode.should eq(before)
      end
    end
  end

  describe "#add_tag" do
    it "accepts a managed payload" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_tag(builder.add_signature([0x6d_u8] of Storage, [] of Storage)).should eq(0_u32)
    end

    context "at the boundary" do
      it "allows an empty exception payload" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_tag(empty_wasm_signature(builder)).should eq(0_u32)
      end
    end

    context "just past the boundary" do
      it "rejects the first return type" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        signature = builder.add_signature([] of Storage, [0x7f_u8] of Storage)
        expect_raises(ArgumentError, /tag must have no results/) { builder.add_tag(signature) }
      end
    end
  end

  describe "#add_global" do
    it "assigns a separate index space for globals" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      empty_wasm_function(builder)
      initializer = Crystal::WasmGC::Binary.new
      initializer.length_constant(42)
      builder.add_global(0x7f_u8, initializer).should eq(0_u32)
    end

    context "at the boundary" do
      it "encodes a zero constant" do
        require_wasm_gc_tools(node: false)
        builder = Crystal::WasmGC::ModuleBuilder.new
        initializer = Crystal::WasmGC::Binary.new
        initializer.length_constant(0)
        builder.add_global(0x7f_u8, initializer, false)
        Crystal::WasmGC::WatPrinter.print(builder.encode).should contain("i32.const 0")
      end
    end

    context "just past the boundary" do
      it "rejects a missing initializer" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, /Missing WasmGC global initializer/) do
          builder.add_global(0x7f_u8, Crystal::WasmGC::Binary.new)
        end
      end
    end
  end

  describe "#declare_function" do
    it "emits one declarative element for repeated requests" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      index = empty_wasm_function(builder)
      builder.declare_function(index)
      declared = builder.encode
      builder.declare_function(index)
      builder.encode.should eq(declared)
    end

    context "at the boundary" do
      it "declares the last assigned index" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        index = empty_wasm_function(builder)
        before = builder.encode
        builder.declare_function(index)
        builder.encode.should_not eq(before)
      end
    end

    context "just past the boundary" do
      it "refuses the first missing index" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, /Unknown WasmGC function 0/) { builder.declare_function(0) }
      end
    end
  end

  describe "#add_data" do
    it "copies passive segment bytes on registration" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      payload = Bytes[1]
      builder.add_data(payload)
      before = builder.encode
      payload[0] = 2_u8
      builder.encode.should eq(before)
    end

    context "at the boundary" do
      it "retains an empty segment in the index space" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        builder.add_data(Bytes.empty).should eq(0_u32)
        builder.add_data(Bytes[0]).should eq(1_u32)
      end
    end

    context "just past the boundary" do
      it "refuses a missing segment" do
        expect_raises(ArgumentError, /wrong number of arguments/) { check_missing_wasm_data }
      end
    end
  end

  describe "#encode" do
    it "orders type, import, function, tag, global, export, element, data count, code, data and names" do
      require_wasm_gc_tools(node: false)
      builder = Crystal::WasmGC::ModuleBuilder.new
      builder.add_array(0x78_u8)
      signature = empty_wasm_signature(builder)
      builder.add_import("host", "run", signature)
      builder.add_tag(signature)
      initializer = Crystal::WasmGC::Binary.new
      initializer.length_constant(0)
      builder.add_global(0x7f_u8, initializer)
      body = Crystal::WasmGC::Binary.new
      body.raw(Bytes[0x41, 0, 0x41, 1, 0xfb, 9, 0])
      body.unsigned(builder.add_data(Bytes[42]))
      body.raw(Bytes[0x1a, 0x10, 0])
      index = builder.add_function("dispatch", signature, [] of Storage, body)
      builder.declare_function(index)
      builder.add_export("run", index)
      binary = builder.encode
      builder.encode.should eq(binary)
      wat = Crystal::WasmGC::WatPrinter.print(binary)
      wat.should contain("array.new_data")
      wat.should contain("dispatch")
      wat.should contain("(tag")
    end

    context "at the boundary" do
      it "encodes an empty module" do
        Crystal::WasmGC::ModuleBuilder.new.encode.should eq(Bytes[0, 97, 115, 109, 1, 0, 0, 0])
      end
    end

    context "just past the boundary" do
      it "rejects a packed local and permits a corrected second encoding" do
        require_wasm_gc_tools(node: false)
        builder = Crystal::WasmGC::ModuleBuilder.new
        locals = [0x78_u8] of Storage
        builder.add_function("bad", empty_wasm_signature(builder), locals, Crystal::WasmGC::Binary.new)
        expect_raises(ArgumentError, /Invalid WasmGC value type 120/) { builder.encode }
        locals[0] = 0x7f_u8
        Crystal::WasmGC::WatPrinter.print(builder.encode).should contain("local")
      end
    end
  end
end

describe Crystal::WasmGC::ModuleBuilder do
  describe "#mark_mutable" do
    it "propagates a child store back to the declaring field only" do
      builder = Crystal::WasmGC::ModuleBuilder.new
      parent = builder.add_struct(nil, [0x7f_u8] of Storage, mutable: false)
      child = builder.add_struct(parent, [0x7f_u8, 0x7e_u8] of Storage, mutable: false)
      before = builder.encode
      before[-2, 2].should eq(Bytes[0x7e, 0])
      builder.mark_mutable(child, 0_u32)
      after = builder.encode
      after[-4, 4].should eq(Bytes[0x7f, 1, 0x7e, 0])
      after.should_not eq(before)
      builder.mark_mutable(parent, 0_u32)
      builder.encode.should eq(after)
    end

    context "at the boundary" do
      it "changes the last declared field" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        slot = builder.reserve_type
        builder.add_struct(nil, [0x7f_u8] of Storage, mutable: false, slot: slot)
        builder.encode.last.should eq(0)
        builder.mark_mutable(slot, 0_u32)
        builder.encode.last.should eq(1)
      end
    end

    context "just past the boundary" do
      it "refuses a missing type and out-of-range position without changing the layout" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        slot = builder.add_struct(nil, [0x7f_u8] of Storage, mutable: false)
        before = builder.encode
        expect_raises(KeyError, "Missing hash key: 1") { builder.mark_mutable(1_u32, 0_u32) }
        builder.encode.should eq(before)
        expect_raises(IndexError, "Index out of bounds") { builder.mark_mutable(slot, 1_u32) }
        builder.encode.should eq(before)
      end
    end
  end

  describe "#start=" do
    it "inserts a start section only after registering the initializer" do
      require_wasm_gc_tools(node: false)
      builder = Crystal::WasmGC::ModuleBuilder.new
      index = empty_wasm_function(builder)
      Crystal::WasmGC::WatPrinter.print(builder.encode).should_not contain("(start ")
      builder.start = index
      Crystal::WasmGC::WatPrinter.print(builder.encode).should contain("(start ")
    end

    context "at the boundary" do
      it "accepts the last registered function" do
        require_wasm_gc_tools(node: false)
        builder = Crystal::WasmGC::ModuleBuilder.new
        empty_wasm_function(builder)
        builder.start = empty_wasm_function(builder)
        Crystal::WasmGC::WatPrinter.print(builder.encode).should contain("(start ")
      end
    end

    context "just past the boundary" do
      it "rejects a missing function before emitting the section" do
        builder = Crystal::WasmGC::ModuleBuilder.new
        expect_raises(ArgumentError, /Unknown WasmGC function/) { builder.start = 0_u32 }
        empty_wasm_function(builder)
        expect_raises(ArgumentError, /Unknown WasmGC function/) { builder.start = 1_u32 }
      end
    end
  end
end
