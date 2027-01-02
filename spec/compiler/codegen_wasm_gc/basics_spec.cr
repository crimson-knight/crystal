require "./spec_helper"

describe "WasmGC language basics" do
  before_each { require_wasm_gc_tools }

  it "keeps a boxed false behind a module inside a union false in every condition" do
    source = <<-'CRYSTAL'
      module Tag
      end
      struct Bool
        include Tag
      end
      struct Int32
        include Tag
      end
      class Holder
        def initialize(@value : Tag | String | Nil)
        end
        def value : Tag | String | Nil
          @value
        end
        def report : Nil
          puts value ? "true" : "false"
          puts !value
          while value
            puts "body"
            break
          end
        end
      end
      Holder.new(false).report
      Holder.new(true).report
      Holder.new("ok").report
      Holder.new(0).report
      Holder.new(nil).report
      CRYSTAL
    expected = "false\ntrue\ntrue\nfalse\nbody\ntrue\nfalse\nbody\ntrue\nfalse\nbody\nfalse\ntrue\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reads literal constants, initializes a declared local and evaluates discarded assignments" do
    source = <<-'CRYSTAL'
      LABEL = "body"
      ENABLED = true
      LETTER = 'X'
      label : String = LABEL
      _ = puts label if ENABLED
      puts LETTER
      CRYSTAL
    run_managed_source(source).should eq("body\nX\n")
  end

  it "evaluates the receiver once and tests the live member of a union" do
    source = <<-'CRYSTAL'
      def value(text : Bool) : Int32 | String
        puts "receiver"
        text ? "word" : 7
      end

      puts value(true).responds_to?(:bytesize)
      puts value(false).responds_to?(:bytesize)
      puts value(true)
      puts value(false)
      CRYSTAL
    run_managed_source(source).should eq("receiver\ntrue\nreceiver\nfalse\nreceiver\nword\nreceiver\n7\n")
  end

  it "widens mixed integer comparisons and converts integer and float representations" do
    source = <<-'CRYSTAL'
      puts 1 < 4294967295_u32
      puts 1_u32 < -1
      puts 7.to_f64.to_f32
      puts 2.5_f32.to_f64
      CRYSTAL
    run_managed_source(source).should eq("true\nfalse\n7.0\n2.5\n")
  end

  describe "#!" do
    it "negates only false and nil and evaluates its operand once" do
      source = <<-'CRYSTAL'
        def negate(value : Bool | Nil | Int32 | String) : Bool
          !value
        end
        def test(value : Bool) : Bool
          puts "once"
          value
        end
        puts !test(false)
        puts !true
        puts !nil
        puts !""
        puts !0
        puts negate(false)
        puts negate(true)
        puts negate(nil)
        puts negate(0)
        puts negate("yes")
        CRYSTAL
      run_managed_source(source).should eq("once\ntrue\nfalse\ntrue\nfalse\nfalse\ntrue\nfalse\ntrue\nfalse\nfalse\n")
    end
    context "at the boundary" do
      it "accepts puts !!false" do
        run_managed_source("puts !!false").should eq("false\n")
      end
    end

    context "just past the boundary" do
      it "requires exactly one operand" do
        run_managed_source("puts !false").should eq("true\n")
        expect_raises(ManagedCompilationError, /^Error: unexpected token: EOF$/m) do
          compile_refusal("!")
        end
      end
    end
  end

  describe "#%" do
    it "uses the divisor's sign and returns zero at MIN % -1" do
      source = <<-'CRYSTAL'
        puts -5 % 3
        puts 5 % -3
        puts -5 % -3
        puts -6 % 3
        puts Int32::MIN % -1
        puts 1 % Int32::MIN
        puts UInt32::MAX % 2_u32
        CRYSTAL
      run_managed_source(source).should eq("1\n-1\n-2\n0\n0\n-2147483647\n1\n")
    end
    context "at the boundary" do
      it "accepts puts UInt64::MAX % 1_u64" do
        run_managed_source("puts UInt64::MAX % 1_u64").should eq("0\n")
      end
    end

    context "just past the boundary" do
      it "rejects 1.%() with missing input" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Int32#%' \(given 0, expected 1\)$/m) do
          compile_refusal("1.%()")
        end
      end
    end
  end

  describe "#//" do
    it "rounds toward negative infinity and accepts exact negative quotients" do
      source = <<-'CRYSTAL'
        puts -5 // 3
        puts 5 // -3
        puts -5 // -3
        puts -6 // 3
        puts 1 // Int32::MIN
        puts UInt32::MAX // 2_u32
        CRYSTAL
      run_managed_source(source).should eq("-2\n-2\n1\n-2\n-1\n2147483647\n")
    end
    context "at the boundary" do
      it "accepts puts Int64::MIN // 1_i64" do
        run_managed_source("puts Int64::MIN // 1_i64").should eq("-9223372036854775808\n")
      end
    end

    context "just past the boundary" do
      it "rejects 1.//() with missing input" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Int32#\/\/' \(given 0, expected 1\)$/m) do
          compile_refusal("1.//()")
        end
      end
    end
  end

  {% for bits in [8, 16, 32, 64] %}
    it "checks signed and unsigned {{bits}}-bit limits and refuses zero for both operations" do
      source = <<-CRYSTAL
        puts Int{{bits}}::MIN // 1_i{{bits}}
        puts Int{{bits}}::MAX // -1_i{{bits}}
        puts Int{{bits}}::MIN % -1_i{{bits}}
        puts -1_i{{bits}} % Int{{bits}}::MAX
        puts -1_i{{bits}} // Int{{bits}}::MAX
        puts UInt{{bits}}::MAX // 1_u{{bits}}
        puts UInt{{bits}}::MAX % UInt{{bits}}::MAX
        puts UInt{{bits}}::MIN // 1_u{{bits}}
        begin
          puts Int{{bits}}::MIN // -1_i{{bits}}
        rescue error : ArgumentError
          puts error.message
        end
        begin
          puts Int{{bits}}::MAX % 0_i{{bits}}
        rescue error : DivisionByZeroError
          puts error.message
        end
        begin
          puts UInt{{bits}}::MIN // 0_u{{bits}}
        rescue error : DivisionByZeroError
          puts error.message
        end
        CRYSTAL
      expected = "#{Int{{bits.id}}::MIN}\n#{-Int{{bits.id}}::MAX}\n0\n#{Int{{bits.id}}::MAX - 1}\n-1\n#{UInt{{bits.id}}::MAX}\n0\n0\nOverflow: Int{{bits}}::MIN / -1\nDivision by 0\nDivision by 0\n"
      run_managed_source(source, release: true).should eq(expected)
    end
  {% end %}

  describe "#each" do
    it "visits zero, one and grown value arrays in order with next and break" do
      source = <<-'CRYSTAL'
        values = Array(Int32).new
        values.each { |v| puts "unexpected" }
        values << 1
        values.each { |v| puts v }
        values << 2
        values << 3
        values << 4
        total = 0
        values.each do |value|
          next if value == 2
          break if value == 4
          puts value
          total += value
        end
        puts total
        CRYSTAL
      run_managed_source(source).should eq("1\n1\n3\n4\n")
    end

    it "reads references again after a block grows the array" do
      source = <<-'CRYSTAL'
        words = Array(String).new
        words << "first"
        words.each do |word|
          puts word
          words << "second" if word == "first"
        end
        puts words.size
        CRYSTAL
      run_managed_source(source).should eq("first\nsecond\n2\n")
    end
    context "at the boundary" do
      it "accepts [255_u8].each { |byte| puts byte }" do
        run_managed_source("[255_u8].each { |byte| puts byte }").should eq("255\n")
      end
    end

    context "just past the boundary" do
      it "rejects [1].each with missing input" do
        expect_raises(ManagedCompilationError, /^Error: 'Array\(Int32\)#each' is expected to be invoked with a block, but no block was given$/m) do
          compile_refusal("[1].each")
        end
      end
    end
  end
end

describe "Crystal::LiteralExpander" do
  before_each { require_wasm_gc_tools }

  describe "#expand" do
    it "constructs nested, reference and typed empty literals with independent storage" do
      source = <<-'CRYSTAL'
        empty = [] of Int32
        puts empty.size
        empty << 42
        puts empty[0]
        words = ["a", "b"]
        puts words[0]
        puts words[1]
        matrix = [[1, 2, 3], [4]]
        puts matrix.size
        puts matrix[0][2]
        matrix[0] << 5
        puts matrix[0][3]
        puts matrix[1][0]
        CRYSTAL
      run_managed_source(source).should eq("0\n42\na\nb\n2\n3\n5\n4\n")
    end

    context "at the boundary" do
      it "evaluates each element once from left to right before the first growth" do
        source = <<-'CRYSTAL'
          def trace(index : Int32) : Int32
            puts index
            index * 2
          end
          values = [trace(1), trace(2) + 1, trace(3)]
          puts values.size
          puts values[0]
          puts values[1]
          puts values[2]
          values << 7
          puts values[2]
          puts values[3]
          puts "end" unless values[4]?
          CRYSTAL
        run_managed_source(source).should eq("1\n2\n3\n3\n2\n5\n6\n6\n7\nend\n")
      end
    end

    context "just past the boundary" do
      it "rejects an untyped empty literal and a mismatched element" do
        run_managed_source("puts ![1]").should eq("false\n")
        expect_raises(ManagedCompilationError, /^Error: for empty arrays use '\[\] of ElementType'$/m) do
          compile_refusal("[]")
        end
        expect_raises(ManagedCompilationError, /^Error: expected argument #1 to 'Array\(Int32\)#<<' to be Int32, not String$/m) do
          compile_refusal(%(["x"] of Int32))
        end
      end
    end
  end
end

describe "WasmGC iteration boundaries" do
  before_each { require_wasm_gc_tools }

  it "returns the break value and limits a nested loop exit to that loop" do
    source = <<-'CRYSTAL'
      found = [1, 2, 3].each do |value|
        while value == 1
          puts "nested"
          break
        end
        next if value == 1
        break value if value == 2
        puts "missed"
      end
      if found
        puts found
      end
      CRYSTAL
    run_managed_source(source).should eq("nested\n2\n")
  end

  it "retains a literal's last value when refusing an invalid index or signed divisor" do
    source = <<-'CRYSTAL'
      items = [127_i8]
      puts items[0]
      begin
        puts items[1]
      rescue IndexError
        puts "end"
      end
      begin
        puts items[0] // 0_i8
      rescue DivisionByZeroError
        puts items[0]
      end
      begin
        puts 255_u8 % 0_u8
      rescue DivisionByZeroError
        puts "zero"
      end
      CRYSTAL
    run_managed_source(source).should eq("127\nend\n127\nzero\n")
  end
end
