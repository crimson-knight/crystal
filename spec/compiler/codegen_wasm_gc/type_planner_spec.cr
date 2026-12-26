require "./spec_helper"
require "../../../src/compiler/crystal/codegen_wasm_gc/wat_printer"

# Check the recursion group and field indices from the actual typed program.
private def managed_layout(source : String, release : Bool = false) : String
  with_tempfile("layout.cr", "layout.wasm") do |input, output|
    File.write(input, source)
    diagnostics = IO::Memory.new
    flags = ["build", "--no-color", "--target", "wasm32-gc", "--prelude", "wasm_gc/prelude", input, "-o", output]
    flags << "--release" if release
    status = Process.run("bin/crystal", flags, error: diagnostics)
    unless status.success?
      File.exists?(output).should be_false
      raise ArgumentError.new(diagnostics.to_s)
    end
    Crystal::WasmGC::WatPrinter.print(File.read(output).to_slice)
  end
end

private def recursive_layout_source : String
  <<-CRYSTAL
    class ChainLink
      def initialize(@label : String, @previous : ChainLink?)
      end

      def label : String
        @label
      end

      def previous : ChainLink?
        @previous
      end
    end

    head = ChainLink.new("last", ChainLink.new("first", nil))
    puts head.label
    if tail = head.previous
      puts tail.label
    end
    CRYSTAL
end

private def assigned_layout_source(kind : String) : String
  <<-CRYSTAL
    #{kind} Position
      def initialize(@label : String)
      end

      def label : String
        @label
      end

      def move : Nil
        @label = "after"
      end
    end

    original = Position.new("before")
    copy = original
    copy.move
    puts original.label
    puts copy.label
    CRYSTAL
end

describe "Crystal::WasmGC::TypePlanner" do
  describe "#index" do
    it "copies the packed field of a concrete generic struct" do
      require_wasm_gc_tools
      source = <<-'CRYSTAL'
        struct Slot(T)
          def initialize(@value : T)
          end
          def value : T
            @value
          end
          def value=(value : T) : T
            @value = value
          end
        end
        original = Slot(UInt8).new(255_u8)
        copy = original
        copy.value = 0_u8
        puts original.value
        puts copy.value
        CRYSTAL
      run_managed_source(source).should eq("255\n0\n")
    end

    it "emits one immutable string layout and packed storage for repeated literals" do
      require_wasm_gc_tools(node: false)
      wat = managed_layout(%(puts "hello"\nputs "again"))
      wat.should contain("(array (mut i8))")
      wat.should contain("(struct.new ")
      wat.should contain("(sub ")
      wat.should_not contain("(mut i32)")
      wat.scan(/\(array \(mut i8\)\)/).size.should eq(1)
    end

    it "keeps the payload types of two concrete generic instances distinct" do
      require_wasm_gc_tools
      output = run_managed_source(<<-CRYSTAL)
        class Boxed(T)
          def initialize(@content : T)
          end

          def content : T
            @content
          end
        end

        puts Boxed(String).new("one").content
        puts Boxed(UInt8).new(255_u8).content
        CRYSTAL
      output.should eq("one\n255\n")
    end

    context "at the boundary" do
      it "plans a nil-terminated recursive object graph in one recursion group" do
        require_wasm_gc_tools
        wat = managed_layout(recursive_layout_source)
        wat.should contain("(rec")
        run_managed_source(recursive_layout_source).should eq("last\nfirst\n")
      end
    end

    context "just past the boundary" do
      it "refuses a recursive generic struct before publishing a module" do
        require_wasm_gc_tools(node: false)
        source = <<-'CRYSTAL'
          struct RecursiveSlot(T)
            def initialize(@previous : RecursiveSlot(T)?)
            end
          end
          original = RecursiveSlot(Int32).new(nil)
          copy = original
          CRYSTAL
        expect_raises(ArgumentError, /recursive struct RecursiveSlot/) { managed_layout(source) }
      end

      it "rejects a missing type before publishing a module" do
        require_wasm_gc_tools(node: false)
        expect_raises(ArgumentError, /undefined constant MissingType/) do
          managed_layout("MissingType.new")
        end
      end
    end
  end

  describe "#field_index" do
    it "keeps inherited fields ahead of newly declared fields" do
      require_wasm_gc_tools
      output = run_managed_source(<<-CRYSTAL)
        class Entry
          def initialize(@prefix : String)
          end

          def prefix : String
            @prefix
          end
        end

        class ChildEntry < Entry
          def initialize(prefix : String, @suffix : String)
            super(prefix)
          end

          def suffix : String
            @suffix
          end
        end

        entry = ChildEntry.new("parent", "child")
        puts entry.prefix
        puts entry.suffix
        CRYSTAL
      output.should eq("parent\nchild\n")
    end

    context "at the boundary" do
      it "reads both payload slots starting at zero" do
        require_wasm_gc_tools(node: false)
        wat = managed_layout(recursive_layout_source)
        wat.should match(/\(struct\.get \S+ 1\s/)
        wat.should match(/\(struct\.get \S+ 0\s/)
      end
    end

    context "just past the boundary" do
      it "refuses a read beyond the last declared property" do
        require_wasm_gc_tools(node: false)
        expect_raises(ArgumentError, /undefined method 'extra'/) do
          managed_layout("#{recursive_layout_source}\nputs head.extra")
        end
      end
    end
  end

  describe "#field_count" do
    it "allocates all declared fields on a recursive class" do
      require_wasm_gc_tools(node: false)
      wat = managed_layout(recursive_layout_source)
      wat.should match(/\(struct\.new \S+\s/)
    end

    context "at the boundary" do
      it "allocates a fieldless class" do
        require_wasm_gc_tools
        output = run_managed_source(<<-CRYSTAL)
          class Empty
            def label : String
              "empty"
            end
          end
          puts Empty.new.label
          CRYSTAL
        output.should eq("empty\n")
      end
    end

    context "just past the boundary" do
      it "rejects an extra initializer argument" do
        require_wasm_gc_tools(node: false)
        expect_raises(ArgumentError, /wrong number of arguments/) do
          managed_layout(%(#{recursive_layout_source}\nChainLink.new("extra", nil, nil)))
        end
      end
    end
  end

  describe "#copy_value?" do
    it "copies a mutable struct before assigning it" do
      require_wasm_gc_tools
      run_managed_source(assigned_layout_source("struct")).should eq("before\nafter\n")
    end

    context "at the boundary" do
      it "preserves a class reference across the same assignment" do
        require_wasm_gc_tools
        run_managed_source(assigned_layout_source("class")).should eq("after\nafter\n")
      end
    end

    context "just past the boundary" do
      it "rejects a missing assignment source" do
        require_wasm_gc_tools(node: false)
        expect_raises(ArgumentError, /undefined local variable or method 'missing_position'/) do
          managed_layout("copy = missing_position")
        end
      end
    end
  end
end

describe "WasmGC concrete storage" do
  before_each { require_wasm_gc_tools }

  it "passes wide integers and single precision values without allocating boxes" do
    source = <<-'CRYSTAL'
      def wide(value : UInt64) : UInt64
        value
      end
      def single(value : Float32) : Float32
        value + 0.5_f32
      end
      puts wide(18446744073709551615_u64)
      puts -9223372036854775808_i64
      puts single(1.0_f32)
      puts 'λ'
      CRYSTAL
    run_managed_source(source).should eq("18446744073709551615\n-9223372036854775808\n1.5\nλ\n")
    wat = managed_layout(source)
    wat.should contain("(result i64)")
    wat.should contain("(result f32)")
  end

  it "sign extends packed fields and array elements across zero and growth" do
    source = <<-'CRYSTAL'
      class Pair
        def initialize(@a : Int8, @b : Int16)
        end
        def show : Nil
          puts @a
          puts @b
        end
      end
      Pair.new(-128_i8, -32768_i16).show
      list = Array(Int16).new
      list << -32768_i16
      list << 32767_i16
      puts list[0_u8]
      puts list[1_u8]
      CRYSTAL
    run_managed_source(source).should eq("-128\n-32768\n-32768\n32767\n")
    wat = managed_layout(source)
    wat.should contain("struct.get_s")
    wat.should contain("array.get_s")
  end

  it "checks both edges of 64-bit arithmetic before returning a wrapped result" do
    source = <<-'CRYSTAL'
      puts 9223372036854775806_i64 + 1_i64
      puts 18446744073709551614_u64 + 1_u64
      begin
        puts 9223372036854775807_i64 + 1_i64
      rescue OverflowError
        puts "high"
      end
      begin
        puts -9223372036854775808_i64 - 1_i64
      rescue OverflowError
        puts "low"
      end
      begin
        puts 18446744073709551615_u64 * 2_u64
      rescue OverflowError
        puts "product"
      end
      begin
        puts -1_i64 * -9223372036854775808_i64
      rescue OverflowError
        puts "minimum"
      end
      CRYSTAL
    run_managed_source(source).should eq("9223372036854775807\n18446744073709551615\nhigh\nlow\nproduct\nminimum\n")
  end
end

describe "WasmGC bulk storage" do
  before_each { require_wasm_gc_tools }

  it "initializes one shared literal and copies each append with array.copy" do
    source = <<-'CRYSTAL'
      builder = String::Builder.new
      builder << "tag"
      builder << "tag"
      puts builder.to_s
      CRYSTAL
    wat = managed_layout(source)
    wat.should contain("array.copy")
    wat.should contain("global.get")
    wat.should_not contain("array.new_data")
    run_managed_source(source).should eq("tagtag\n")
  end
end

describe "WasmGC release checks" do
  before_each { require_wasm_gc_tools }

  it "keeps overflow exception allocation inside the failing arm" do
    source = <<-'CRYSTAL'
      number = 0_u16
      while number < 5_u16
        number += 1_u16
      end
      puts number
      CRYSTAL
    wat = managed_layout(source, release: true)
    wat.should_not match(/\(br_if [^\n]+\s+\(struct\.new /)
    run_managed_source(source, release: true).should eq("5\n")
  end
end

describe "WasmGC unsigned widening" do
  before_each { require_wasm_gc_tools }

  it "elides a redundant overflow test only when both original widths fit the product" do
    source = <<-'CRYSTAL'
      def product(left : UInt16, right : UInt16) : UInt32
        left.to_u32 * right.to_u32
      end
      puts product(65535_u16, 65535_u16)
      CRYSTAL
    managed_layout(source).should contain("i32.mul")
    run_managed_source(source).should eq("4294836225\n")
    run_managed_source("puts 65536_u32 * 65536_u32", exit_code: 1_u8, error_text: "Arithmetic overflow\n").should eq("")
  end
end

describe "WasmGC representation boundaries" do
  before_each { require_wasm_gc_tools }

  describe "#storage" do
    it "leaves primitive parameters unboxed and boxes just a mixed return" do
      source = <<-'CRYSTAL'
        def mixed(value : UInt64, choose : Bool) : UInt64 | String
          choose ? value : "empty"
        end
        if (result = mixed(18446744073709551615_u64, true)).is_a?(UInt64)
          puts result
        end
        CRYSTAL
      managed_layout(source).should contain("(field i64)")
      run_managed_source(source).should eq("18446744073709551615\n")
    end

    context "at the boundary" do
      it "keeps booleans in i32 and Float64 in f64" do
        source = "def f(test : Bool) : Float64\ntest ? 1.0 : 0.0\nend\nputs f(false)"
        managed_layout(source).should contain("(result f64)")
        run_managed_source(source).should eq("0.0\n")
      end
    end

    context "just past the boundary" do
      it "refuses unsupported 128-bit literals" do
        run_managed_source("puts 9223372036854775807_i64").should eq("9223372036854775807\n")
        expect_raises(ArgumentError, /unsupported number/) { managed_layout("v = 1_i128") }
      end
    end
  end

  describe "#load_opcode" do
    it "zero extends full-width unsigned packed values" do
      source = "values = [65535_u16]\nputs values[0]"
      managed_layout(source).should contain("array.get_u")
      run_managed_source(source).should eq("65535\n")
    end

    context "at the boundary" do
      it "sign extends the lowest packed byte" do
        run_managed_source("puts [-128_i8][0]").should eq("-128\n")
      end
    end

    context "just past the boundary" do
      it "refuses values below and above the packed range" do
        run_managed_source("puts [-128_i8][0]\nputs [65535_u16][0]").should eq("-128\n65535\n")
        expect_raises(ArgumentError, /doesn't fit|out of range|Invalid/) { managed_layout("puts [-129_i8][0]") }
        expect_raises(ArgumentError, /doesn't fit|out of range|Invalid/) { managed_layout("puts [65536_u16][0]") }
      end
    end
  end
end
