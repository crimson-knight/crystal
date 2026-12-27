require "../../spec_helper"

describe "Call errors" do
  it "says wrong number of arguments (to few arguments)" do
    assert_error <<-CRYSTAL, "wrong number of arguments for 'foo' (given 0, expected 1)"
      def foo(x)
      end

      foo
      CRYSTAL
  end

  it "says wrong number of arguments even if other overloads don't match by block" do
    assert_error <<-CRYSTAL, "wrong number of arguments for 'foo' (given 0, expected 1)"
      def foo(x)
      end

      def foo(x, y)
        yield
      end

      foo
      CRYSTAL
  end

  it "says not expected to be invoked with a block" do
    assert_error <<-CRYSTAL, "'foo' is not expected to be invoked with a block, but a block was given"
      def foo
      end

      foo {}
      CRYSTAL
  end

  it "says expected to be invoked with a block" do
    assert_error <<-CRYSTAL, "'foo' is expected to be invoked with a block, but no block was given"
      def foo
        yield
      end

      foo
      CRYSTAL
  end

  it "says missing named argument" do
    assert_error <<-CRYSTAL, "missing argument: x"
      def foo(*, x)
      end

      foo
      CRYSTAL
  end

  it "says missing named arguments" do
    assert_error <<-CRYSTAL, "missing arguments: x, y"
      def foo(*, x, y)
      end

      foo
      CRYSTAL
  end

  it "says no parameter named" do
    assert_error <<-CRYSTAL, "no parameter named 'x'"
      def foo
      end

      foo(x: 1)
      CRYSTAL
  end

  it "says no parameters named" do
    assert_error <<-CRYSTAL, "no parameters named 'x', 'y'"
      def foo
      end

      foo(x: 1, y: 2)
      CRYSTAL
  end

  it "says argument already specified" do
    assert_error <<-CRYSTAL, "argument for parameter 'x' already specified"
      def foo(x)
      end

      foo(1, x: 2)
      CRYSTAL
  end

  it "says type mismatch for positional argument" do
    assert_error <<-CRYSTAL, "expected argument #2 to 'foo' to be Int32, not Char"
      def foo(x : Int32, y : Int32)
      end

      foo(1, 'a')
      CRYSTAL
  end

  it "says type mismatch for positional argument with two options" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to be Int32 or String, not Char"
      def foo(x : Int32)
      end

      def foo(x : String)
      end

      foo('a')
      CRYSTAL
  end

  it "says type mismatch for positional argument with three options" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to be Bool, Int32 or String, not Char"
      def foo(x : Int32)
      end

      def foo(x : String)
      end

      def foo(x : Bool)
      end

      foo('a')
      CRYSTAL
  end

  it "says type mismatch for named argument " do
    assert_error <<-CRYSTAL, "expected argument 'x' to 'foo' to be Int32, not Char"
      def foo(x : Int32, y : Int32)
      end

      foo(y: 1, x: 'a')
      CRYSTAL
  end

  it "replaces free variables in positional argument" do
    assert_error <<-CRYSTAL, "expected argument #2 to 'foo' to be Int32, not Char"
      def foo(x : T, y : T) forall T
      end

      foo(1, 'a')
      CRYSTAL
  end

  it "replaces free variables in named argument" do
    assert_error <<-CRYSTAL, "expected argument 'y' to 'foo' to be Int32, not Char"
      def foo(x : T, y : T) forall T
      end

      foo(x: 1, y: 'a')
      CRYSTAL
  end

  it "replaces generic type var in positional argument" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'Foo(Int32).foo' to be Int32, not Char"
      class Foo(T)
        def self.foo(x : T)
        end
      end

      Foo(Int32).foo('a')
      CRYSTAL
  end

  it "replaces generic type var in named argument" do
    assert_error <<-CRYSTAL, "expected argument 'y' to 'Foo(Int32).foo' to be Int32, not Char"
      class Foo(T)
        def self.foo(x : T, y : T)
        end
      end

      Foo(Int32).foo(x: 1, y: 'a')
      CRYSTAL
  end

  it "says type mismatch for positional argument even if there are overloads that don't match" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to be Char or Int32, not String"
      def foo(x : Int32)
      end

      def foo(x : Char)
      end

      def foo(x : Char, y : Int32)
      end

      foo("hello")
      CRYSTAL
  end

  it "says type mismatch for symbol against enum (did you mean)" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to match a member of enum Color.\n\nDid you mean :red?"
      enum Color
        Red
        Green
        Blue
      end

      def foo(x : Color)
      end

      foo(:rred)
      CRYSTAL
  end

  it "says type mismatch for symbol against enum (list all possibilities when 10 or less)" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to match a member of enum Color.\n\nOptions are: :red, :green, :blue, :violet and :purple"
      enum Color
        Red
        Green
        Blue
        Violet
        Purple
      end

      def foo(x : Color)
      end

      foo(:hello_world)
      CRYSTAL
  end

  it "says type mismatch for symbol against enum, named argument case" do
    assert_error <<-CRYSTAL, "expected argument 'x' to 'foo' to match a member of enum Color.\n\nDid you mean :red?"
      enum Color
        Red
        Green
        Blue
      end

      def foo(x : Color)
      end

      foo(x: :rred)
      CRYSTAL
  end

  it "errors on argument if more types are given than expected" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to be Int32, not (Int32 | Nil)"
      def foo(x : Int32)
      end

      def foo(x : Char)
      end

      foo(1 || nil)
      CRYSTAL
  end

  it "errors on argument if more types are given than expected, shows all expected types" do
    assert_error <<-CRYSTAL, "expected argument #1 to 'foo' to be Char or Int32, not (Char | Int32 | Nil)"
      def foo(x : Int32)
      end

      def foo(x : Char)
      end

      foo(1 ? nil : (1 || 'a'))
      CRYSTAL
  end

  it "errors on argument if argument matches in all overloads but with different types in other arguments" do
    assert_error <<-CRYSTAL, "expected argument #2 to 'foo' to be Int32, not (Int32 | Nil)"
      def foo(x : String, y : Int32, w : Int32)
      end

      def foo(x : String, y : Nil, w : Char)
      end

      foo("a", 1 || nil, 1)
      CRYSTAL
  end

  describe "method signatures in error traces" do
    it "includes named argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(y: Int32)'"
        def foo(x)
        end

        def bar(**opts)
          foo
        end

        bar(y: 1)
        CRYSTAL
    end

    it "includes named arguments" do
      assert_error <<-CRYSTAL, "instantiating 'bar(y: Int32, z: String)'"
        def foo(x)
        end

        def bar(**opts)
          foo
        end

        bar(y: 1, z: "")
        CRYSTAL
    end

    it "includes positional and named argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, y: String)'"
        def foo(x)
        end

        def bar(*args, **opts)
          foo
        end

        bar(1, y: "")
        CRYSTAL
    end

    it "expands single splat argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32)'"
        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(*{1})
        CRYSTAL
    end

    it "expands single splat argument, more elements" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, String)'"
        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(*{1, ""})
        CRYSTAL
    end

    it "expands single splat argument, empty tuple" do
      assert_error <<-CRYSTAL, "instantiating 'bar()'"
        #{tuple_new}

        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(*Tuple.new)
        CRYSTAL
    end

    it "expands positional and single splat argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, String)'"
        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(1, *{""})
        CRYSTAL
    end

    it "expands positional and single splat argument, more elements" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, String, Bool)'"
        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(1, *{"", true})
        CRYSTAL
    end

    it "expands positional and single splat argument, empty tuple" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32)'"
        #{tuple_new}

        def foo(x)
        end

        def bar(*args)
          foo
        end

        bar(1, *Tuple.new)
        CRYSTAL
    end

    it "expands double splat argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(y: Int32)'"
        def foo(x)
        end

        def bar(**opts)
          foo
        end

        bar(**{y: 1})
        CRYSTAL
    end

    it "expands double splat argument, more elements" do
      assert_error <<-CRYSTAL, "instantiating 'bar(y: Int32, z: String)'"
        def foo(x)
        end

        def bar(**opts)
          foo
        end

        bar(**{y: 1, z: ""})
        CRYSTAL
    end

    it "expands double splat argument, empty named tuple" do
      assert_error <<-CRYSTAL, "instantiating 'bar()'"
        #{named_tuple_new}

        def foo(x)
        end

        def bar(**opts)
          foo
        end

        bar(**NamedTuple.new)
        CRYSTAL
    end

    it "expands positional and double splat argument" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, y: String)'"
        def foo(x)
        end

        def bar(*args, **opts)
          foo
        end

        bar(1, **{y: ""})
        CRYSTAL
    end

    it "expands positional and double splat argument, more elements" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32, y: String, z: Bool)'"
        def foo(x)
        end

        def bar(*args, **opts)
          foo
        end

        bar(1, **{y: "", z: true})
        CRYSTAL
    end

    it "expands positional and double splat argument, empty named tuple" do
      assert_error <<-CRYSTAL, "instantiating 'bar(Int32)'"
        #{named_tuple_new}

        def foo(x)
        end

        def bar(*args, **opts)
          foo
        end

        bar(1, **NamedTuple.new)
        CRYSTAL
    end

    it "uses `T.method` instead of `T.class#method`" do
      assert_error <<-CRYSTAL, "instantiating 'Bar.bar()'"
        def foo(x)
        end

        class Bar
          def self.bar
            foo
          end
        end

        Bar.bar
        CRYSTAL
    end

    it "uses `T.method` instead of `T:module#method`" do
      assert_error <<-CRYSTAL, "instantiating 'Bar.bar()'"
        def foo(x)
        end

        module Bar
          def self.bar
            foo
          end
        end

        Bar.bar
        CRYSTAL
    end
  end
end

private def tuple_new
  <<-CRYSTAL
    struct Tuple
      def self.new(*args)
        args
      end
    end
    CRYSTAL
end

private def named_tuple_new
  <<-CRYSTAL
    struct NamedTuple
      def self.new(**opts)
        opts
      end
    end
    CRYSTAL
end

private COORDINATE_OVERLOADS = <<-'CRYSTAL'
  module HeadingProbe
    extend self

    def direction(vertical : Float32, horizontal : Float32) : Nil
    end

    def direction(vertical : Float64, horizontal : Float64) : Nil
    end

    def direction(vertical : Float32, horizontal : Float64) : Nil
    end

    def direction(vertical : Float64, horizontal : Float32) : Nil
    end
  end
  CRYSTAL

describe "Call errors for numeric overloads" do
  describe "#raise_matches_not_found" do
    it "keeps the union coverage error when no argument fails every overload outright" do
      error = assert_error <<-CRYSTAL, "expected argument #2 to 'locate' to be Int32, not (Int32 | Nil)"
        def locate(label : String, row : Int32, column : Int32)
        end
        def locate(label : String, row : Nil, column : Char)
        end
        locate("a", 1 || nil, 1)
        CRYSTAL
      error.line_number.should eq(5)
      (error.message || "").should contain("locate(label : String, row : Int32, column : Int32)")
      (error.message || "").should contain("locate(label : String, row : Nil, column : Char)")
    end

    context "at the boundary" do
      it "accepts each pair and a reversed named pair" do
        {"1.0_f32, 2.0_f32", "1.0_f32, 2.0", "1.0, 2.0_f32", "1.0, 2.0", "horizontal: 1.0_f32, vertical: 2.0"}.each do |operands|
          assert_type(COORDINATE_OVERLOADS + "\nHeadingProbe.direction(#{operands})") { nil_type }
        end
      end
    end

    context "just past the boundary" do
      it "selects the first argument even when the second literal can convert" do
        {"true, 1.0_f32", "true, 1.0", "true, false"}.each do |operands|
          source = COORDINATE_OVERLOADS + "\nHeadingProbe.direction(#{operands})"
          error = expect_raises(TypeException, "expected argument #1 to 'HeadingProbe.direction' to be Float32 or Float64, not Bool") do
            semantic(source)
          end
          error.line_number.should eq(16)
          error.column_number.should eq(24)
          (error.message || "").should contain("Overloads are:")
        end
      end

      it "selects the second argument at the end of either literal" do
        { {"1.0_f32", 33_u8}, {"1.0", 29_u8} }.each do |literal, column|
          source = COORDINATE_OVERLOADS + "\nHeadingProbe.direction(#{literal}, true)"
          error = assert_error(source, "expected argument #2 to 'HeadingProbe.direction' to be Float32 or Float64, not Bool")
          error.line_number.should eq(16)
          error.column_number.should eq(column)
        end
      end

      it "selects the rejected keyword in either order and after a positional argument" do
        {
          {"vertical: true, horizontal: 1.0", "vertical", 24_u8},
          {"horizontal: true, vertical: 1.0_f32", "horizontal", 24_u8},
          {"horizontal: 1.0, vertical: true", "vertical", 41_u8},
          {"vertical: 1.0_f32, horizontal: true", "horizontal", 43_u8},
          {"1.0_f32, horizontal: true", "horizontal", 33_u8},
        }.each do |operands, keyword, column|
          source = COORDINATE_OVERLOADS + "\nHeadingProbe.direction(#{operands})"
          error = assert_error(source, "expected argument '#{keyword}' to 'HeadingProbe.direction' to be Float32 or Float64, not Bool")
          error.line_number.should eq(16)
          error.column_number.should eq(column)
        end
      end

      it "reports arity at the method before judging individual operands" do
        { {"", 0_u8}, {"1.0", 1_u8}, {"1.0, 1.0, 1.0", 3_u8} }.each do |operands, count|
          source = COORDINATE_OVERLOADS + "\nHeadingProbe.direction(#{operands})"
          error = assert_error(source, "wrong number of arguments for 'HeadingProbe.direction' (given #{count}, expected 2)")
          error.line_number.should eq(16)
          error.column_number.should eq(14)
        end
      end
    end

    it "reports the rejected Bool for every ordered subset of the overloads" do
      signatures = COORDINATE_OVERLOADS.lines.select(&.includes?("def direction("))
      signatures.size.should eq(4)
      orders = 0_u8
      (1_u8..4_u8).each do |size|
        signatures.each_permutation(size.to_i32) do |order|
          declarations = String.build do |source|
            source << "module HeadingProbe\n  extend self\n"
            order.each { |signature| source << signature << "\n  end\n" }
            source << "end\n"
          end

          # One declaration accepts this pair exactly. Replacing either
          # coordinate with Bool leaves that as the only common rejection.
          vertical = order.first.includes?("vertical : Float32") ? "1.0_f32" : "1.0"
          horizontal = order.first.includes?("horizontal : Float32") ? "2.0_f32" : "2.0"
          assert_type(declarations + "HeadingProbe.direction(#{vertical}, #{horizontal})") { nil_type }
          {
            {"true, #{horizontal}", "#1", "vertical"},
            {"#{vertical}, true", "#2", "horizontal"},
            {"horizontal: #{horizontal}, vertical: true", "'vertical'", "vertical"},
            {"vertical: #{vertical}, horizontal: true", "'horizontal'", "horizontal"},
          }.each do |operands, rejected, coordinate|
            types = ["Float32", "Float64"].select do |type|
              order.any? { |signature| signature.includes?("#{coordinate} : #{type}") }
            end
            expected = "expected argument #{rejected} to 'HeadingProbe.direction' to be #{types.join(" or ")}, not Bool"
            assert_error(declarations + "HeadingProbe.direction(#{operands})", expected)
          end
          orders += 1_u8
        end
      end
      orders.should eq(64)
    end

    it "lists only the overload covering part of a union in either declaration order" do
      ["Char", "Int32"].each_permutation do |order|
        declarations = order.map { |type| "def foo(x : #{type}) : Nil\nend\n" }.join
        error = assert_error(declarations + "foo(1 || nil)", "expected argument #1 to 'foo' to be Int32, not (Int32 | Nil)")
        error.column_number.should eq(5)
      end
    end

    it "blames the Bool when an earlier or later overload can convert the other literal" do
      ["x : String, y : Int32", "x : Float64, y : Char"].each_permutation do |order|
        declarations = order.map { |signature| "def foo(#{signature}) : Nil\nend\n" }.join
        {
          {"1.0_f32, true", "#2", 14_u8},
          {"x: 1.0_f32, y: true", "'y'", 17_u8},
          {"y: true, x: 1.0_f32", "'y'", 5_u8},
        }.each do |operands, rejected, column|
          error = assert_error(declarations + "foo(#{operands})", "expected argument #{rejected} to 'foo' to be Char or Int32, not Bool")
          error.column_number.should eq(column)
        end
      end
    end
  end
end

# Generate the compiler's raw input records. Each signature has at most
# one entry for a given argument. A match contributes no entry.
private module OverloadMismatchProof
  alias Entry = Crystal::Call::ArgumentTypeMismatch
  alias Candidate = Crystal::Call::ArgumentsTypeMismatch

  # Positional indexes and external names use the diagnostic record's type.
  def self.options(program : Crystal::Program, argument : Int32 | String) : Array(Array(Entry))
    [
      [] of Entry,
      [Entry.new(argument, program.char, program.int32, nil)],
      [Entry.new(argument, program.int32, program.union_of(program.int32, program.nil), [program.nil] of Crystal::Type)],
      [Entry.new(argument, program.float64, program.float32, [] of Crystal::Type)],
    ]
  end

  # Count outright rejections in the raw input independently of the
  # compiler's search. A covered argument never receives a unanimous vote.
  def self.check(candidates : Array(Candidate)) : Nil
    entries = candidates.flat_map(&.errors)
    votes = entries.select(&.extra_types.nil?).map(&.index_or_name)
    unanimous = votes.find { |key| votes.count(key) == candidates.size }
    selected = Candidate.first_reportable(candidates)

    if unanimous
      selected.should eq(entries.find { |entry| entry.index_or_name == unanimous }),
        "Report the first argument rejected outright by every overload"
    elsif partial = entries.find(&.extra_types)
      selected.should eq(partial),
        "With no common rejection report the first partial match, even when its extra type list is empty"
    else
      selected.should be_nil,
        "Leave the diagnostic to general overload lookup when there is neither a common rejection nor a partial match"
    end
  end

  # Append every possible signature, then undo it before the next sibling.
  def self.walk(choices : Array(Candidate), candidates : Array(Candidate), remaining : UInt8) : UInt32
    check(candidates)
    visited = 1_u32
    if remaining > 0_u8
      choices.each do |choice|
        candidates << choice
        visited += walk(choices, candidates, remaining - 1_u8)
        candidates.pop
      end
    end
    visited
  end
end

describe Crystal::Call::ArgumentsTypeMismatch do
  describe ".first_reportable" do
    it "reports a common rejection before an earlier partially covered argument" do
      program = Crystal::Program.new
      mixed = program.union_of(program.int32, program.nil)
      partial = Crystal::Call::ArgumentTypeMismatch.new("x", program.int32, mixed, [program.nil] of Crystal::Type)
      other = Crystal::Call::ArgumentTypeMismatch.new("x", program.char, mixed, nil)
      rejected = Crystal::Call::ArgumentTypeMismatch.new("y", program.string, program.bool, nil)
      failures = [
        Crystal::Call::ArgumentsTypeMismatch.new([partial, rejected]),
        Crystal::Call::ArgumentsTypeMismatch.new([other, rejected]),
      ]
      Crystal::Call::ArgumentsTypeMismatch.first_reportable(failures).should eq(rejected)
      Crystal::Call::ArgumentsTypeMismatch.first_reportable(failures.reverse).should eq(rejected)
    end

    context "at the boundary" do
      it "checks every match combination for up to four signatures in each argument order" do
        program = Crystal::Program.new
        { {0, 1}, {"x", "y"}, {"y", "x"}, {0, "y"} }.each do |first, second|
          choices = [] of Crystal::Call::ArgumentsTypeMismatch
          left = OverloadMismatchProof.options(program, first)
          right = OverloadMismatchProof.options(program, second)
          left.each do |one|
            right.each do |two|
              choices << Crystal::Call::ArgumentsTypeMismatch.new(one + two)
            end
          end
          choices.size.should eq(16)
          active = [] of Crystal::Call::ArgumentsTypeMismatch
          OverloadMismatchProof.walk(choices, active, 4_u8).should eq(69_905)
          active.should be_empty
        end
      end
    end

    context "just past the boundary" do
      it "leaves an absent or fully matched argument list to the general diagnostic" do
        empty = [] of Crystal::Call::ArgumentsTypeMismatch
        Crystal::Call::ArgumentsTypeMismatch.first_reportable(empty).should be_nil
        empty << Crystal::Call::ArgumentsTypeMismatch.new([] of Crystal::Call::ArgumentTypeMismatch)
        Crystal::Call::ArgumentsTypeMismatch.first_reportable(empty).should be_nil
      end
    end
  end
end
