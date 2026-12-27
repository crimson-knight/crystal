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
    expected = "9223372036854775807\n18446744073709551615\nhigh\nlow\nproduct\nminimum\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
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

  describe "#runtime_members" do
    it "keeps concrete implementations of a generic module in fields, arrays and hashes" do
      source = <<-'CRYSTAL'
        module Measurement(T)
        end
        class Left
          include Measurement(Int32)
          def value : Int32
            7
          end
        end
        class Right
          include Measurement(Int32)
          def value : Int32
            8
          end
        end
        class Holder
          def initialize(@reading : Measurement(Int32))
          end
          def reading : Measurement(Int32)
            @reading
          end
        end
        def pick(flag : Bool) : Measurement(Int32)
          flag ? Left.new : Right.new
        end
        puts pick(true).value
        puts pick(false).value
        puts Holder.new(Left.new).reading.value
        list_of_readings = [Left.new, Right.new] of Measurement(Int32)
        puts list_of_readings[0].value
        puts list_of_readings[1].value
        table = {} of String => Measurement(Int32)
        table["yes"] = Left.new
        puts table["yes"].value
        CRYSTAL
      expected = "7\n8\n7\n7\n8\n7\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "preserves the sole implementation of a generic module and the absent case" do
        source = <<-'CRYSTAL'
          module Show(T)
          end
          class A
            include Show(Int32)
          end
          class Holder
            def initialize(@value : Show(Int32)?)
            end
            def check : Nil
              puts @value ? "yes" : "no"
            end
          end
          Holder.new(A.new).check
          Holder.new(nil).check
          CRYSTAL
        expected = "yes\nno\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "retains the specialization behind a generic class result" do
        source = <<-'CRYSTAL'
          class Container(T)
            def initialize(@value : T)
            end
            def value : T
              @value
            end
          end
          def create(flag : Bool) : Container
            flag ? Container(Int32).new(1) : Container(String).new("word")
          end
          puts create(true).value
          puts create(false).value
          CRYSTAL
        expected = "1\nword\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "refuses a runtime query that would depend on the chosen proc wrapper" do
        source = <<-'CRYSTAL'
          def stop : NoReturn
            raise "boom"
          end
          action : Proc(Int32) | Proc(String) = -> { stop }
          puts action.is_a?(Proc(Int32))
          puts action.is_a?(Proc(String))
          CRYSTAL
        error = expect_raises(ManagedCompilationError, /refusal\.cr:5:6/) { compile_refusal(source) }
        (error.message || "").should contain("wasm32-gc does not support runtime type tests for Proc(Int32)")
      end
    end
  end

  describe "#buffer_element" do
    it "keeps mixed array slots boxed across growth and a replacement" do
      source = <<-'CRYSTAL'
        list_of_entries = Array(Int32 | String | Nil).new(1_u8)
        list_of_entries << 5
        saved = 0_u8
        initial = list_of_entries[saved]
        puts initial if initial
        list_of_entries << "five"
        first = list_of_entries[saved]
        last = list_of_entries[-1]
        puts first if first
        puts last if last
        list_of_entries[0_u32] = nil
        puts "missing" unless list_of_entries[saved]
        last = list_of_entries[-1]
        puts last if last
        CRYSTAL
      expected = "5\n5\nfive\nmissing\nfive\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "uses the declared callback type when writing an array or a hash" do
        source = <<-'CRYSTAL'
          list_of_jobs = [] of Proc(Nil) | String
          list_of_jobs << -> { puts "ran"; 1 }
          job = list_of_jobs[0]
          if job.is_a?(String)
            puts job
          else
            job.call
          end
          table = {} of String => (Proc(Nil) | String)
          table["key"] = ->{ puts "hash"; 1 }
          job = table["key"]
          if job.is_a?(String)
            puts job
          else
            job.call
          end
          table["key"] = "replaced"
          text = table["key"]
          puts text if text.is_a?(String)
          CRYSTAL
        expected = "ran\nhash\nreplaced\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "copies mutable structs into a mixed array, a hash and a callback parameter" do
        source = <<-'CRYSTAL'
          struct Score
            def initialize(@total : Int32)
            end
            def add : Nil
              @total += 1
            end
            def total : Int32
              @total
            end
          end
          score = Score.new(9)
          list_of_scores = [] of Score | String
          list_of_scores << score
          table = {} of String => (Score | String)
          table["key"] = score
          score.add
          previous = list_of_scores[0]
          puts previous.total if previous.is_a?(Score)
          previous = table["key"]
          puts previous.total if previous.is_a?(Score)
          report = ->(result : Score | String) do
            if result.is_a?(Score)
              result.add
              puts result.total
            else
              puts result
            end
          end
          report.call(score)
          report.call("next")
          puts score.total
          CRYSTAL
        expected = "9\n9\n11\nnext\n10\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "rejects a type outside the mixed element union before writing a module" do
        expect_raises(ManagedCompilationError, /Int32.*String|String.*Int32/) do
          compile_refusal("values = [] of Int32 | String\nvalues << true")
        end
      end
    end
  end

  describe "#match" do
    it "selects a generic class, a generic subclass and the unrelated fallback" do
      source = <<-'CRYSTAL'
        class Parent
        end
        class Leaf(T) < Parent
        end
        class Child(T) < Leaf(T)
        end
        class Other < Parent
        end
        def choose(index : Int32) : Parent
          return Leaf(Int32).new if index == 0
          return Child(String).new if index == 1
          Other.new
        end
        def show(value : Parent) : Nil
          puts value.is_a?(Leaf)
          case value
          when Leaf
            puts "leaf"
          else
            puts "other"
          end
        end
        show(choose(0))
        show(choose(1))
        show(choose(2))
        CRYSTAL
      expected = "true\nleaf\ntrue\nleaf\nfalse\nother\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "matches a class family in method overloads with a base class fallback" do
      source = <<-'CRYSTAL'
        class Base
        end
        class Leaf(T) < Base
        end
        class Other < Base
        end
        def show(entry : Leaf) : Nil
          puts "leaf"
        end
        def show(entry : Base) : Nil
          puts "base"
        end
        def pick(flag : Bool)
          flag ? Leaf(Int32).new : Other.new
        end
        show(pick(true))
        show(pick(false))
        CRYSTAL
      expected = "leaf\nbase\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "uses the exact type of a single proc beside a varying argument" do
      source = <<-'CRYSTAL'
        def run(value : Int32, job : Proc(Nil)) : Nil
          puts "int nil"
        end
        def run(value : String, job : Proc(Nil)) : Nil
          puts "string nil"
        end
        def run(value : Int32, job : Proc(Int32)) : Nil
          puts "int int"
        end
        def run(value : String, job : Proc(Int32)) : Nil
          puts "string int"
        end
        def pick(flag : Bool)
          flag ? 5 : "a"
        end
        run(pick(true), -> { 1 })
        run(pick(false), -> { 1 })
        run(pick(true), -> { nil })
        run(pick(false), -> { nil })
        CRYSTAL
      expected = "int int\nstring int\nint nil\nstring nil\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "dispatches each stored member of a union parameter before adapting the argument" do
      source = <<-'CRYSTAL'
        def run(job : Proc(Nil) | String) : Nil
          puts "nil or string"
        end
        def run(job : Proc(Int32)) : Nil
          puts "int"
        end
        def pick(number : Int32)
          return -> { 1 } if number == 0
          return -> { nil } if number == 1
          "s"
        end
        run(pick(0))
        run(pick(1))
        run(pick(2))
        CRYSTAL
      expected = "int\nnil or string\nnil or string\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "converts argument values to the callback signature and retains evaluation order" do
      source = <<-'CRYSTAL'
        def produce(number : Int32) : Int32
          puts number
          number
        end
        use = ->(job : Proc(Nil) | String) do
          if job.is_a?(String)
            puts job
          else
            job.call
          end
          nil
        end
        use.call(-> { puts "ran"; 1 })
        use.call("here")
        show = ->(first : Int32 | String, second : Int32?) do
          puts first
          puts second if second
          puts second.nil?
        end
        show.call(produce(3), produce(4))
        show.call("s", nil)
        CRYSTAL
      expected = "ran\nhere\n3\n4\n3\n4\nfalse\ns\ntrue\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "tests the stored signature through a callback type alias" do
      source = <<-'CRYSTAL'
        alias Operation = Proc(Int32) | Proc(Nil)
        def pick(job : Proc(Nil)) : Nil
          puts "nil"
        end
        def pick(job : Proc(Int32)) : Nil
          puts job.call
        end
        def choose(flag : Bool) : Operation
          flag ? ->{ 42 } : ->{ nil }
        end
        pick(choose(true))
        pick(choose(false))
        CRYSTAL
      expected = "42\nnil\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "selects the only exact alternative when two other results can be discarded" do
        source = <<-'CRYSTAL'
          def choose(job : Proc(Nil)) : Nil
            puts "void"
          end
          def choose(job : Proc(Int32)) : Nil
            puts "int"
          end
          def choose(job : Proc(String)) : Nil
            puts "str"
          end
          def check(flag : Bool) : Nil
            active = flag ? -> { 1 } : -> { "ok" }
            choose(active)
          end
          check(true)
          check(false)
          CRYSTAL
        expected = "int\nstr\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "preserves the refusal for a proc identity test outside dispatch" do
        source = "callback = \"a\" == \"b\" ? -> { nil } : -> { 42 }\nputs callback.is_a?(Proc(Nil))"
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) { compile_refusal(source) }
        (error.message || "").should contain("wasm32-gc does not support runtime type tests for Proc(Nil)")
      end
    end
  end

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
        expect_raises(ArgumentError, /Int128 \(unsupported number\)/) { managed_layout("v = 1_i128") }
        expect_refusal(1_u8, "Int128 (unsupported number)", "v = 1_i128")
        expect_refusal(1_u8, "UInt128 (unsupported number)", "v = 1_u128")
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
