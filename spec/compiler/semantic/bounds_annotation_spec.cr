require "../../spec_helper"

private def checked_bound(type : String, rule : String) : Crystal::BoundsAnnotation
  program = top_level_semantic("@[Bounds(value: #{rule})]\ndef read(value : #{type})\nend").program
  Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.first, program)["value"]
end

describe "method annotations" do
  describe "#top_level_semantic" do
    it "finds an unused declaration" do
      top_level_semantic("@[Bounds(returns: 1..2)]\ndef read : Int32\nend").program.list_of_bounded_methods.size.should eq(1)
    end

    context "at the boundary" do
      it "leaves plain methods out" do
        top_level_semantic("def read\nend").program.list_of_bounded_methods.should be_empty
      end
    end

    context "just past the boundary" do
      it "rejects untyped returns before a call" do
        expect_raises(Crystal::TypeException, "explicit type") { top_level_semantic("@[Bounds(returns: 1..1)]\ndef read\nend") }
      end
    end
  end

  describe "#process_annotations" do
    it "keeps unrelated annotations legal" do
      assert_no_errors "@[Deprecated]\nclass Sample\nend"
    end

    context "at the boundary" do
      it "allows Bounds on methods" do
        assert_no_errors "@[Bounds(returns: :non_nil)]\ndef read : Int32\nend"
      end
    end

    context "just past the boundary" do
      it "rejects a misplaced annotation" do
        expect_raises(Crystal::TypeException, "applies to methods") { semantic("@[Bounds(x: 1..2)]\nmodule Sample\nend") }
      end
    end
  end

  describe "#visit" do
    it "records the class receiver" do
      result = semantic("class Demo\n@[Bounds(returns: 0..1)]\ndef self.read : Int32\nend\nend")
      result.program.list_of_bounded_methods.first.short_reference.should eq("Demo.read")
    end

    context "at the boundary" do
      it "keeps parameter names scoped to their method" do
        assert_no_errors "@[Bounds(x: 1..1)]\ndef a(x : Int32)\nend\n@[Bounds(x: 0..0)]\ndef b(x : Int32)\nend"
      end
    end

    context "just past the boundary" do
      it "rejects an unknown parameter" do
        expect_raises(Crystal::TypeException, "unknown") { semantic("@[Bounds(x: 0..1)]\ndef a(y : Int32)\nend") }
      end
    end
  end

  describe "#process_def_annotations" do
    it "allows annotations to coexist" do
      assert_no_errors "@[Deprecated]\n@[Bounds(x: 1..2)]\ndef a(x : Int32)\nend"
    end

    context "at the boundary" do
      it "combines independent keys" do
        assert_no_errors "@[Bounds(x: 1..2)]\n@[Bounds(returns: 1..2)]\ndef a(x : Int32) : Int32\nend"
      end
    end

    context "just past the boundary" do
      it "rejects a duplicate key across annotations" do
        expect_raises(Crystal::TypeException, "duplicate bound") { semantic("@[Bounds(x: 1..1)]\n@[Bounds(x: 1..1)]\ndef a(x : Int32)\nend") }
      end
    end
  end
end

describe Crystal::BoundsAnnotation do
  describe ".from" do
    it "reads a named parameter" do
      checked_bound("Int32", "2..12").maximum.should eq(12)
    end

    context "at the boundary" do
      it "reads a single value" do
        checked_bound("UInt8", "[255]").list_of_values.should eq([255])
      end
    end

    context "just past the boundary" do
      it "refuses a value beyond the declared type" do
        expect_raises(Crystal::TypeException, "outside") { checked_bound("UInt8", "[256]") }
      end
    end
  end

  describe ".new" do
    it "checks the nil marker" do
      checked_bound("String?", ":nilable").nullable?.should be_true
    end

    ["Nil", "Object", "Value", "Int32 | String | Nil"].each do |type|
      it "accepts :nilable for #{type}" do
        checked_bound(type, ":nilable").nullable?.should be_true
      end

      it "rejects :non_nil for #{type}" do
        expect_raises(Crystal::TypeException, "'value' is :nilable according to its type") do
          checked_bound(type, ":non_nil")
        end
      end
    end

    it "checks a Nil result through an alias" do
      assert_no_errors "alias Nothing = Nil\n@[Bounds(returns: :nilable)]\ndef empty : Nothing\nend"
      assert_error "alias Nothing = Nil\n@[Bounds(returns: :non_nil)]\ndef empty : Nothing\nend", "'returns' is :nilable"
    end

    it "still requires a single value type for numeric ranges" do
      expect_raises(Crystal::TypeException, "single type") { checked_bound("Int32 | String | Nil", "1..2") }
    end

    context "at the boundary" do
      it "accepts false as the only alternative" do
        checked_bound("Bool", "[false]").list_of_values.should eq([false])
      end
    end

    context "just past the boundary" do
      it "rejects a number where a Bool is required" do
        expect_raises(Crystal::TypeException, "Bool literal") { checked_bound("Bool", "[0]") }
      end
    end
  end

  describe "#length?" do
    it "distinguishes a character count from a value" do
      checked_bound("String", "1..2").length?.should be_true
    end

    context "at the boundary" do
      it "allows empty collections" do
        checked_bound("Array(String)", "0..0").length?.should be_true
      end
    end

    context "just past the boundary" do
      it "rejects a negative character count" do
        expect_raises(Crystal::TypeException, "outside") { checked_bound("String", "-1..0") }
      end
    end
  end

  describe "#integer?" do
    it "recognizes the abstract integer type" do
      checked_bound("Int", "0..1").integer?.should be_true
    end

    context "at the boundary" do
      it "preserves integers above the signed 32-bit range" do
        checked_bound("UInt32", "2147483648..2147483648").integer?.should be_true
      end
    end

    context "just past the boundary" do
      it "rejects a fractional endpoint" do
        expect_raises(Crystal::TypeException, "expected an integer") { checked_bound("Int32", "0..1.5") }
      end
    end
  end

  describe "#integer_limits" do
    it "returns limits for the actual integer width" do
      checked_bound("Int16", "1..10").integer_limits.should eq({-32768, 32767})
    end

    context "at the boundary" do
      it "keeps a full unsigned domain" do
        checked_bound("UInt8", "0..255").integer_limits.should eq({0, 255})
      end
    end

    context "just past the boundary" do
      it "refuses a value below the signed domain" do
        expect_raises(Crystal::TypeException, "outside") { checked_bound("Int8", "-129..0") }
      end
    end
  end

  describe ".previous_integer" do
    it "crosses zero even for an unsigned input" do
      Crystal::BoundsAnnotation.previous_integer(0_u128).should eq(-1_i128)
    end

    context "at the boundary" do
      it "returns to the signed domain at exactly Int128::MAX" do
        first_unsigned = Int128::MAX.to_u128 + 1_u128
        Crystal::BoundsAnnotation.previous_integer(first_unsigned + 1_u128).should eq(first_unsigned)
        Crystal::BoundsAnnotation.previous_integer(first_unsigned).should be_a(Int128)
        Crystal::BoundsAnnotation.previous_integer(first_unsigned).should eq(Int128::MAX)
        Crystal::BoundsAnnotation.previous_integer(Int128::MIN + 1).should eq(Int128::MIN)
      end
    end

    context "just past the boundary" do
      it "rejects a predecessor below the smallest signed value" do
        expect_raises(OverflowError, "Arithmetic overflow") { Crystal::BoundsAnnotation.previous_integer(Int128::MIN) }
      end
    end
  end

  describe ".next_integer" do
    it "crosses zero from a negative value" do
      Crystal::BoundsAnnotation.next_integer(-1_i128).should eq(0_i128)
    end

    context "at the boundary" do
      it "widens exactly when a successor needs the unsigned high bit" do
        first_unsigned = Int128::MAX.to_u128 + 1_u128
        Crystal::BoundsAnnotation.next_integer(Int128::MAX - 1).should eq(Int128::MAX)
        Crystal::BoundsAnnotation.next_integer(Int128::MAX).should eq(first_unsigned)
        Crystal::BoundsAnnotation.next_integer(first_unsigned).should eq(first_unsigned + 1_u128)
        Crystal::BoundsAnnotation.next_integer(UInt128::MAX - 1).should eq(UInt128::MAX)
      end
    end

    context "just past the boundary" do
      it "rejects a successor beyond the widest unsigned value" do
        expect_raises(OverflowError, "Arithmetic overflow") { Crystal::BoundsAnnotation.next_integer(UInt128::MAX) }
      end
    end
  end

  describe "#previous_float" do
    it "steps by the declared precision" do
      checked_bound("Float32", "0.0..1.0").previous_float(1.0).should eq(1.0_f32.prev_float.to_f64)
    end

    context "at the boundary" do
      it "includes the last value before an exclusive end" do
        checked_bound("Float64", "0.0...1.0").maximum.should eq(1.0.prev_float)
      end
    end

    context "just past the boundary" do
      it "rejects a half-open singleton" do
        expect_raises(Crystal::TypeException, "empty range") { checked_bound("Float64", "1.0...1.0") }
      end
    end
  end

  describe "#next_float" do
    it "advances a double" do
      checked_bound("Float64", "0.0..1.0").next_float(1.0).should eq(1.0.next_float)
    end

    context "at the boundary" do
      it "advances a single precision zero" do
        checked_bound("Float32", "0.0..0.0").next_float(0.0).should eq(0.0_f32.next_float.to_f64)
      end
    end

    context "just past the boundary" do
      it "rejects reversed floating limits" do
        expect_raises(Crystal::TypeException, "empty range") { checked_bound("Float32", "1.0..0.0") }
      end
    end
  end

  it "checks unused methods, resolves aliases and normalizes an exclusive edge" do
    result = semantic <<-CRYSTAL
      @[Bounds(count: 1...2, returns: 0..255)]
      def read(count : Count) : UInt8
        1_u8
      end

      alias Count = Int32
      CRYSTAL
    program = result.program
    fields = Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.first, program)
    fields["count"].minimum.should eq(1)
    fields["count"].maximum.should eq(1)
    fields["returns"].maximum.should eq(255)
  end

  it "distinguishes string enums from collection lengths" do
    bound = checked_bound("String?", %(["red", "blue"]))
    bound.list_of_values.should eq(["red", "blue"])
    bound.nullable?.should be_true
    expect_raises(Crystal::TypeException, "scalar literals") do
      checked_bound("Array(String)", %(["red", "blue"]))
    end
  end

  it "allows length zero, nullable values, negative numbers and scalar alternatives" do
    assert_no_errors <<-CRYSTAL
      @[Bounds(text: 0..0, tags: 0..1, rate: -0.5..0.5, mode: ["a", "b"], returns: :nilable)]
      def accept(text : String, tags : Array(Int32), rate : Float64, mode : String?) : Int32?
      end
      CRYSTAL
  end

  it "allows the exact signed and unsigned limits" do
    assert_no_errors <<-CRYSTAL
      @[Bounds(delta: -128..127, byte: 0..255, count: 0..4294967295)]
      def limits(delta : Int8, byte : UInt8, count : UInt32)
      end
      CRYSTAL
  end

  ["String", "Array(Int8)"].each do |type|
    it "rejects a count one above Int32::MAX for #{type}" do
      expect_raises(Crystal::TypeException, "outside 0..2147483647") { checked_bound(type, "0..2147483648") }
    end
  end

  it "checks a field-specific reason on a range or enum" do
    checked_bound("UInt8", %({0..255, "Bad byte"})).maximum.should eq(255)
    checked_bound("String?", %({["A"], "Bad name"})).list_of_values.should eq(["A"])
    expect_raises(Crystal::TypeException, "outside 0..255") { checked_bound("UInt8", %({0..256, "Bad byte"})) }
  end

  ["{1..2}", "{1..2, nil}", "{1..2, 1}", %({1..2, " "}), %({1..2, "A", "B"}), %({:non_nil, "no"})].each do |rule|
    it "rejects an invalid rejection contract #{rule}" do
      expect_raises(Crystal::TypeException, %(expected {limit, "message"}, {limit, ExceptionClass} or {limit, ExceptionClass, "message"} for 'value')) { checked_bound("Int32", rule) }
    end
  end

  it "rejects a rejection message on a return value" do
    assert_error %(@[Bounds(returns: {1..2, "bad"})]\ndef read : Int32\nend), "rejection message only applies to parameters"
  end

  {
    "Int8"   => {"-128", "127", "-129", "128"},
    "UInt8"  => {"0", "255", "-1", "256"},
    "Int16"  => {"-32768", "32767", "-32769", "32768"},
    "UInt16" => {"0", "65535", "-1", "65536"},
    "Int32"  => {"-2147483648", "2147483647", "-2147483649", "2147483648"},
    "UInt32" => {"0", "4294967295", "-1", "4294967296"},
    "Int64"  => {"#{Int64::MIN}_i64", "#{Int64::MAX}_i64", "-9223372036854775809_i128", "9223372036854775808_u64"},
    "UInt64" => {"0", "#{UInt64::MAX}_u64", "-1", "18446744073709551616_u128"},
  }.each do |type, limits|
    it "checks both #{type} edges, both neighbors and an absent endpoint" do
      low, high, below, above = limits
      bound = checked_bound(type, "#{low}..#{high}")
      bound.integer_limits.should eq({bound.minimum, bound.maximum})
      expect_raises(Crystal::TypeException, "outside") { checked_bound(type, "#{below}..#{high}") }
      expect_raises(Crystal::TypeException, "outside") { checked_bound(type, "#{low}..#{above}") }
      expect_raises(Crystal::TypeException, "'value' needs both range ends") { checked_bound(type, "#{low}..") }
    end
  end

  it "checks the outermost 128-bit limits and signedness" do
    checked_bound("Int128", "#{Int128::MIN}_i128..#{Int128::MAX}_i128").maximum.should eq(Int128::MAX)
    checked_bound("UInt128", "0..#{UInt128::MAX}_u128").maximum.should eq(UInt128::MAX)
    checked_bound("Int", "#{Int128::MIN}_i128..#{UInt128::MAX}_u128").integer_limits.should eq({Int128::MIN, UInt128::MAX})
    expect_raises(Crystal::TypeException, "outside") { checked_bound("Int128", "0..170141183460469231731687303715884105728_u128") }
    expect_raises(Crystal::TypeException, "outside") { checked_bound("UInt128", "-1..0") }
    expect_raises(Crystal::TypeException, "'value' needs both range ends") { checked_bound("Int", "0..") }
    expect_raises(Crystal::SyntaxException, "doesn't fit in an Int128") { checked_bound("Int", "-170141183460469231731687303715884105729_i128..0") }
    expect_raises(Crystal::SyntaxException, "doesn't fit in an UInt128") { checked_bound("Int", "0..340282366920938463463374607431768211456_u128") }
  end

  [
    "Char", "Symbol", "Bool", "Pointer(UInt8)", "Tuple(Int32)", "NamedTuple(key: Int32)",
    "Float32x4", "Int32x4", "StaticArray(UInt8, 2)", "Slice(Int8)", "Hash(String, Int32)",
    "Proc(Int32)", "Number", "Float", "Reference", "Struct", "Void", "NoReturn",
  ].each do |type|
    it "accepts only a matching nilability marker for a nonnumeric #{type} range" do
      checked_bound(type, ":non_nil").nullable?.should be_false
      reason = type == "Float" ? "not the abstract Float" : "a range applies to numbers, String characters, Array items or Bytes; 'value' is "
      expect_raises(Crystal::TypeException, reason) { checked_bound(type, "0..1") }
      expect_raises(Crystal::TypeException, "is :non_nil") { checked_bound(type, ":nilable") }
    end
  end

  it "accepts the last finite values as range ends at both precisions" do
    # The exact digits, since the float rule refuses a shorter spelling that rounds.
    {"Float32" => "#{"%.0f" % Float32::MAX.to_f64}.0", "Float64" => "#{"%.0f" % Float64::MAX}.0"}.each do |type, maximum|
      bound = checked_bound(type, "-#{maximum}..#{maximum}")
      bound.minimum.should eq(-bound.maximum.as(Float64))
      bound.maximum.should eq(type == "Float32" ? Float32::MAX.to_f64 : Float64::MAX)
      expect_raises(Crystal::TypeException, "'value' needs both range ends") { checked_bound(type, "0.0..") }
    end
  end

  it "rejects wrong scalar kinds and nonliteral expressions" do
    expect_raises(Crystal::TypeException, "allowed-value lists take String, Bool, integer or float values; 'value' is Char") { checked_bound("Char", "['a']") }
    expect_raises(Crystal::TypeException, "allowed-value lists take String, Bool, integer or float values; 'value' is Symbol") { checked_bound("Symbol", "[:a]") }
    expect_raises(Crystal::TypeException, "a range end for 'value' must be a number literal, a constant path or a negated constant path, not (1 + 1)") { checked_bound("Int32", "0..(1 + 1)") }
    expect_raises(Crystal::TypeException, "single type") { checked_bound("String | Int32", "[1]") }
    expect_raises(Crystal::TypeException, "limit 1.0e40 for 'value : Float32' overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38") { checked_bound("Float32", "0.0..1.0e40") }
  end

  {
    "x: 0..256"       => "outside 0..255",
    "x: -1..255"      => "outside 0..255",
    "x: 0...0"        => "empty range",
    "x: 2..1"         => "empty range",
    "x: 1.1..2.1"     => "expected an integer",
    "x: 1.."          => "'x' needs both range ends",
    "x: [1, \"two\"]" => "expected an integer",
    "x: [1, 1]"       => "duplicate allowed value",
    "x: [] of Int32"  => "nonempty list",
    "x: :nilable"     => "is :non_nil",
    "x: nil"          => "expects a range",
    "y: 1..2"         => "unknown @[Bounds] parameter",
    "returns: 1..2"   => "explicit type for 'returns'",
    "1..2"            => "expects named limits",
  }.each do |rule, message|
    it "rejects #{rule} on a UInt8 parameter" do
      assert_error "@[Bounds(#{rule})]\ndef test(x : UInt8)\nend", message
    end
  end

  it "requires an explicit parameter type and a named limit" do
    assert_error "@[Bounds(x: 1..2)]\ndef test(x)\nend", "explicit type for 'x'"
    assert_error "class Box\ngetter value : Int32\n@[Bounds(value: 1..100)]\ndef initialize(@value)\nend\nend", "explicit type for 'value'"
    assert_error "@[Bounds]\ndef test\nend", "expects named limits"
    assert_error "@[Bounds(x: 1..2)]\nclass Example\nend", "applies to methods"
    assert_error "@[Bounds(x: 1..2)]\n@[Bounds(x: 2..3)]\ndef test(x : Int32)\nend", "duplicate bound"
  end

  it "rejects negative lengths, incompatible return values and conflicting nilability" do
    assert_error "@[Bounds(x: -1..1)]\ndef test(x : Array(String))\nend", "outside 0.."
    assert_error "@[Bounds(returns: [1])]\ndef test : String\nend", "expected a String literal"
    assert_error "@[Bounds(returns: 0..1)]\ndef test : Bool\nend", "a range applies to numbers, String characters, Array items or Bytes; 'returns' is Bool"
    assert_error "@[Bounds(returns: :non_nil)]\ndef test : String?\nend", "is :nilable"
  end
end

# Checks the last @[Bounds] method of *code*, so a program that requires the
# prelude reads the method written after it.
private def bound_in(code : String, field : String = "x", filename : String? = nil) : Crystal::BoundsAnnotation
  program = top_level_semantic(parse(code, filename: filename)).program
  Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.last, program)[field]
end

private STUB_LIMITS = <<-CRYSTAL
  struct Int32
    MAX = 0x7fffffff_i32
  end
  struct UInt16
    MAX = 0xffff_u16
  end
  class ArgumentError < Exception
  end
  CRYSTAL

describe "named limits" do
  it "resolves a constant range end from the method's scope" do
    bound = bound_in(<<-CRYSTAL, "port")
      class Server
        MAX_PORT = 65_535
        @[Bounds(port: 1..MAX_PORT)]
        def self.listen(port : Int32)
        end
      end
      CRYSTAL
    {bound.minimum, bound.maximum}.should eq({1, 65_535})
    bound.minimum_name.should be_nil
    bound.maximum_name.should eq("MAX_PORT")
  end

  it "evaluates a constant defined from another constant with arithmetic" do
    bound = bound_in(<<-CRYSTAL, "buffer")
      class Pool
        MAX_BUFFER_BYTESIZE = MIN_BUFFER_BYTESIZE * 256
        MIN_BUFFER_BYTESIZE = 4096
        @[Bounds(buffer: MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE)]
        def self.size(buffer : Int32)
        end
      end
      CRYSTAL
    {bound.minimum, bound.maximum}.should eq({4096, 1_048_576})
    {bound.minimum_name, bound.maximum_name}.should eq({"MIN_BUFFER_BYTESIZE", "MAX_BUFFER_BYTESIZE"})
  end

  it "resolves a stdlib type limit" do
    bound = bound_in(%(require "prelude"\n@[Bounds(port: 0..UInt16::MAX)]\ndef listen_on(port : UInt16)\nend), "port")
    {bound.minimum, bound.maximum}.should eq({0, 65_535})
    bound.maximum_name.should eq("UInt16::MAX")
  end

  it "evaluates a checked conversion before arithmetic" do
    bound_in("#{STUB_LIMITS}\nLIMIT = UInt16::MAX.to_i32 + 1\n@[Bounds(x: 0..LIMIT)]\ndef read(x : Int32)\nend").maximum.should eq(65_536)
    expect_raises(Crystal::TypeException, "cannot evaluate constant LIMIT for 'x': Arithmetic overflow") do
      bound_in("#{STUB_LIMITS}\nLIMIT = UInt16::MAX + 1\n@[Bounds(x: 0..LIMIT)]\ndef read(x : Int32)\nend")
    end
  end

  it "looks up constants like the method body does" do
    code = <<-CRYSTAL
      LIMIT = 1
      private FILE_LIMIT = 3
      class Base
        INHERITED = 8
      end
      module Outer
        NESTED = 4
        class Reader < Base
          LIMIT = 2
          @[Bounds(own: 0..LIMIT, file: 0..FILE_LIMIT, outer: 0..NESTED, later: 0..LATER, top: 0..::LIMIT, hidden: 0..HIDDEN, inherited: 0..INHERITED)]
          def self.read(own : Int32, file : Int32, outer : Int32, later : Int32, top : Int32, hidden : Int32, inherited : Int32)
          end
          LATER = 5
          private HIDDEN = 6
        end
      end
      CRYSTAL
    program = top_level_semantic(parse(code, filename: "reader.cr")).program
    private_limit = program.file_module("reader.cr").types["FILE_LIMIT"]?
    private_limit.should be_a(Crystal::Const)
    program.types["FILE_LIMIT"]?.should be_nil
    bounds = Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.last, program)
    {"own" => 2, "file" => 3, "outer" => 4, "later" => 5, "top" => 1, "hidden" => 6, "inherited" => 8}.each do |field, value|
      bounds[field].maximum.should eq(value)
    end
    elsewhere = "module Elsewhere\nFAR = 7\nend\nclass Reader\n@[Bounds(x: 0..%s)]\ndef read(x : Int32)\nend\nend"
    expect_raises(Crystal::TypeException, "undefined constant FAR for 'x'") { bound_in(elsewhere % "FAR") }
    bound_in(elsewhere % "Elsewhere::FAR").maximum.should eq(7)
  end

  it "reads a constant's value from its own namespace" do
    bound = bound_in(<<-CRYSTAL)
      module Sizes
        BASE = 4
        LARGE = BASE * 2
      end
      BASE = 100
      @[Bounds(x: 0..Sizes::LARGE)]
      def read(x : Int32)
      end
      CRYSTAL
    bound.maximum.should eq(8)
  end

  it "evaluates listed constants and rejects equal values" do
    bound = bound_in("MODE_READ = 1_u8\nMODE_WRITE = 2_u8\n@[Bounds(x: [MODE_READ, MODE_WRITE, 4])]\ndef open(x : UInt8)\nend")
    bound.list_of_values.should eq([1, 2, 4])
    bound.list_of_value_names.should eq(["MODE_READ", "MODE_WRITE", nil])
    expect_raises(Crystal::TypeException, "duplicate allowed value for 'x'") do
      bound_in("ONE = 1\nUNO = 0 + 1\n@[Bounds(x: [ONE, UNO])]\ndef open(x : Int32)\nend")
    end
  end

  it "normalizes an exclusive constant end" do
    bound = bound_in("LIMIT = 10\n@[Bounds(x: 0...LIMIT)]\ndef read(x : Int32)\nend")
    {bound.maximum, bound.excluded_maximum}.should eq({9, 10})
    bound_in("@[Bounds(x: 0...10)]\ndef read(x : Int32)\nend").excluded_maximum.should be_nil
    expect_raises(Crystal::TypeException, "empty range for 'x'") { bound_in("ZERO = 0\n@[Bounds(x: 0...ZERO)]\ndef read(x : Int32)\nend") }
  end

  it "accepts a constant character count" do
    bound = bound_in("MAX_TITLE = 80\n@[Bounds(title: 1..MAX_TITLE)]\ndef name_post(title : String)\nend", "title")
    {bound.length?, bound.maximum}.should eq({true, 80})
  end

  it "matches constant kinds to the field type" do
    bound = bound_in("HALF = 0.5\nTOP = 2\n@[Bounds(x: HALF..TOP)]\ndef scale(x : Float64)\nend")
    {bound.minimum, bound.maximum}.should eq({0.5, 2.0})
    bound_in("TENTH = 0.1\n@[Bounds(x: 0.0..TENTH)]\ndef scale(x : Float64)\nend").maximum.should eq(0.1)
    expect_raises(Crystal::TypeException, "constant RATIO is a Float64; expected an integer for 'x'") do
      bound_in("RATIO = 0.5\n@[Bounds(x: 0..RATIO)]\ndef read(x : Int32)\nend")
    end
    expect_raises(Crystal::TypeException, "constant HALF is a Float64; expected an integer for 'x'") do
      bound_in("HALF = 1 / 2\n@[Bounds(x: 0..HALF)]\ndef read(x : Int32)\nend")
    end
    expect_raises(Crystal::TypeException, "limit HUGE = 1.0e+300 for 'x : Float32' overflows at Float32 precision") do
      bound_in("HUGE = 1.0e300\n@[Bounds(x: 0.0..HUGE)]\ndef scale(x : Float32)\nend")
    end
  end

  it "evaluates every listed operator with Crystal's own typing" do
    {
      "(2 + 3) * 4"            => 20,
      "-(7 - 9)"               => 2,
      "+5"                     => 5,
      "17 // 5"                => 3,
      "17 % 5"                 => 2,
      "2 ** 10"                => 1024,
      "6 & 3"                  => 2,
      "6 | 3"                  => 7,
      "6 ^ 3"                  => 5,
      "1 << 20"                => 1_048_576,
      "1024 >> 3"              => 128,
      "Int32::MAX &+ 1"        => Int32::MIN,
      "0_u8 &- 1"              => 255,
      "Int32::MAX &* 2"        => -2,
      "300.to_u16.to_i8!"      => nil,
      "200_u8.to_i"            => 200,
      "3_000_000_000.to_u"     => 3_000_000_000,
      "5_i64.to_i128 * 2"      => 10,
      "UInt16::MAX.to_u64 + 1" => 65_536,
    }.each do |expression, value|
      code = "#{STUB_LIMITS}\nVALUE = #{expression}\n@[Bounds(x: VALUE..VALUE)]\ndef read(x : Int64)\nend"
      if value
        bound_in(code).maximum.should eq(value)
      else
        expect_raises(Crystal::TypeException, "its value is not a constant number expression") { bound_in(code) }
      end
    end
    bound_in("#{STUB_LIMITS}\nVALUE = 2.5.to_f32 * 2\n@[Bounds(x: 0.0..VALUE)]\ndef read(x : Float64)\nend").maximum.should eq(5.0)
    bound_in("VALUE = 1.5.to_i\n@[Bounds(x: 0..VALUE)]\ndef read(x : Int32)\nend").maximum.should eq(1)
  end

  it "evaluates a shared dependency twice without calling it a cycle" do
    code = "BASE = 2\nLEFT = BASE + 1\nRIGHT = BASE * 3\nBOTH = LEFT + RIGHT + BASE\n@[Bounds(x: BASE..BOTH, y: [BOTH, LEFT])]\ndef read(x : Int32, y : Int32)\nend"
    {bound_in(code).minimum, bound_in(code).maximum}.should eq({2, 11})
    bound_in(code, "y").list_of_values.should eq([11, 3])
  end

  it "honors a constant's declared type" do
    bound_in("LIMIT : UInt8 = 255\n@[Bounds(x: 0..LIMIT)]\ndef read(x : UInt8)\nend").maximum.should eq(255)
    bound_in("LIMIT : Float32 = 1\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float64)\nend").maximum.should eq(1.0)
    bound_in("LIMIT : Int32? = 5\n@[Bounds(x: 0..LIMIT)]\ndef read(x : Int32)\nend").maximum.should eq(5)
    {"LIMIT : UInt8 = 256", "OTHER = 1\nLIMIT : UInt8 = OTHER", "LIMIT : Int32 = 0.5"}.each do |declaration|
      expect_raises(Crystal::TypeException, "cannot evaluate constant LIMIT for 'x': its value does not match its declared type") do
        bound_in("#{declaration}\n@[Bounds(x: 0..LIMIT)]\ndef read(x : Int64)\nend")
      end
    end
  end

  {
    {"LIMIT = 255", "UInt8", nil},
    {"LIMIT = 256", "UInt8", "limit LIMIT = 256 for 'x' is outside 0..255"},
    {"LIMIT = Int32::MAX", "Int32", nil},
    {"LIMIT = Int32::MAX.to_i64 + 1", "Int32", "limit LIMIT = 2147483648 for 'x' is outside -2147483648..2147483647"},
    {"LIMIT = Int32::MAX + 1", "Int32", "cannot evaluate constant LIMIT for 'x': Arithmetic overflow"},
    {"ZERO = 0\nLIMIT = 10 // ZERO", "Int32", "cannot evaluate constant LIMIT for 'x': Division by 0"},
    {"LIMIT = 10 % 0", "Int32", "cannot evaluate constant LIMIT for 'x': Division by 0"},
    {"LIMIT = 2 ** -1", "Int32", "cannot evaluate constant LIMIT for 'x': Cannot raise an integer to a negative integer power"},
    {"LIMIT = compute_size", "Int32", "cannot evaluate constant LIMIT for 'x': its value is not a constant number expression"},
    {"LIMIT = \"port\"", "Int32", "cannot evaluate constant LIMIT for 'x': its value is not a constant number expression"},
    {"LIMIT = String", "Int32", "cannot evaluate constant LIMIT for 'x': its value is not a constant number expression"},
    {"LIMIT = 1.min(2)", "Int32", "cannot evaluate constant LIMIT for 'x': its value is not a constant number expression"},
    {"LIMIT = -UInt16::MAX", "Int32", "cannot evaluate constant LIMIT for 'x': its value is not a constant number expression"},
    {"LIMIT = -Int32::MAX - 2", "Int32", "cannot evaluate constant LIMIT for 'x': Arithmetic overflow"},
    {"LIMIT = Float64::INFINITY", "Int32", "cannot evaluate constant LIMIT for 'x': undefined constant Float64::INFINITY"},
    {"LIMIT = OTHER\nOTHER = LIMIT", "Int32", "cannot evaluate constant LIMIT for 'x': it depends on itself"},
    {"LIMIT = LIMIT + 1", "Int32", "cannot evaluate constant LIMIT for 'x': it depends on itself"},
    {"LIMIT = LOOP\nLOOP = LOOP", "Int32", "cannot evaluate constant LIMIT for 'x': LOOP depends on itself"},
    {"LIMIT = MISSING + 1", "Int32", "cannot evaluate constant LIMIT for 'x': undefined constant MISSING"},
    {"enum Color\nRed = 1\nend\nLIMIT = Color::Red", "Int32", "cannot evaluate constant LIMIT for 'x': Color::Red is an enum member, not a number"},
    {"LIMIT = 0.5", "Int32", "constant LIMIT is a Float64; expected an integer for 'x'"},
    {"LIMIT = Int32::MAX", "String", nil},
    {"LIMIT = Int32::MAX.to_i64 + 1", "String", "limit LIMIT = 2147483648 for 'x' is outside 0..2147483647"},
    {"LIMIT = 1", "Char", "a range applies to numbers, String characters, Array items or Bytes; 'x' is Char"},
  }.each do |declarations, type, message|
    it "#{message ? "refuses" : "accepts"} #{declarations.inspect} as the limit of a #{type}" do
      code = "#{STUB_LIMITS}\n#{declarations}\n@[Bounds(x: 0..LIMIT)]\ndef read(x : #{type})\nend"
      if message
        expect_raises(Crystal::TypeException, message) { bound_in(code) }
      else
        bound_in(code).maximum_name.should eq("LIMIT")
      end
    end
  end

  it "refuses a path that names a type or nothing" do
    expect_raises(Crystal::TypeException, "undefined constant MISSING for 'x'") { bound_in("@[Bounds(x: 0..MISSING)]\ndef read(x : Int32)\nend") }
    expect_raises(Crystal::TypeException, "expected a number or a constant for 'x', got type Int32") { bound_in("@[Bounds(x: 0..Int32)]\ndef read(x : Int32)\nend") }
    expect_raises(Crystal::TypeException, "expected a String literal for 'x'") { bound_in("NAME = \"a\"\n@[Bounds(x: [NAME])]\ndef read(x : String)\nend") }
    expect_raises(Crystal::TypeException, "a range end for 'x' must be a number literal, a constant path or a negated constant path, not LIMIT + 1") { bound_in("LIMIT = 1\n@[Bounds(x: 0..LIMIT + 1)]\ndef read(x : Int32)\nend") }
    bound_in("LIMIT = 1\n@[Bounds(x: -LIMIT..0)]\ndef read(x : Int32)\nend").minimum.should eq(-1)
  end
end

describe "exception classes" do
  it "records a named exception class and message" do
    bound = bound_in(<<-CRYSTAL, "port")
      module Amber::Exceptions
        class ConfigurationError < Exception
        end
      end
      class ServerConfig
        @[Bounds(port: {1..65_535, Amber::Exceptions::ConfigurationError, "server.port must be between 1 and 65535, got %{value}"})]
        def self.port_within_range(port : Int64) : Int32
          port.to_i32
        end
      end
      CRYSTAL
    bound.exception_class.to_s.should eq("Amber::Exceptions::ConfigurationError")
    typeof(bound.exception_class).should eq(Crystal::NonGenericClassType?)
    bound.rejection_message.should eq("server.port must be between 1 and 65535, got %{value}")
    bound.list_of_message_parts.should eq(["server.port must be between 1 and 65535, got ", ""])
    bound.declares_rejection?.should be_true
  end

  it "uses the default message with a named class" do
    bound = bound_in("#{STUB_LIMITS}\n@[Bounds(x: {1..2, ArgumentError})]\ndef read(x : Int32)\nend")
    {bound.exception_class.to_s, bound.rejection_message, bound.declares_rejection?}.should eq({"ArgumentError", "Invalid x", true})
  end

  it "resolves the exception class like the method body does" do
    code = <<-CRYSTAL
      class Failure < Exception
      end
      module Config
        class Failure < Exception
        end
        alias Refusal = Failure
        class Reader
          @[Bounds(near: {1..2, Failure}, top: {1..2, ::Failure}, aliased: {1..2, Refusal})]
          def self.read(near : Int32, top : Int32, aliased : Int32)
          end
        end
      end
      CRYSTAL
    program = top_level_semantic(code).program
    bounds = Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.last, program)
    bounds["near"].exception_class.to_s.should eq("Config::Failure")
    bounds["top"].exception_class.to_s.should eq("Failure")
    bounds["aliased"].exception_class.to_s.should eq("Config::Failure")
  end

  it "keeps ArgumentError as the default class" do
    bare = bound_in("@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend")
    {bare.exception_class, bare.rejection_message, bare.declares_rejection?}.should eq({nil, "Invalid x", false})
    paired = bound_in(%(@[Bounds(x: {1..2, "Bad x"})]\ndef read(x : Int32)\nend))
    {paired.exception_class, paired.rejection_message, paired.declares_rejection?}.should eq({nil, "Bad x", true})
  end

  it "accepts the root class and a named default" do
    bound_in(%(@[Bounds(x: {1..2, Exception})]\ndef read(x : Int32)\nend)).exception_class.to_s.should eq("Exception")
    bound_in(%(#{STUB_LIMITS}\n@[Bounds(x: {1..2, ArgumentError, "m"})]\ndef read(x : Int32)\nend)).rejection_message.should eq("m")
    bound_in(%(abstract class Abstract < Exception\nend\n@[Bounds(x: {[1], Abstract, "m"})]\ndef read(x : Int32)\nend)).exception_class.to_s.should eq("Abstract")
  end

  shape = %(expected {limit, "message"}, {limit, ExceptionClass} or {limit, ExceptionClass, "message"} for 'x')
  {
    %({1..2, String, "m"})                  => "expected an Exception class for 'x', got String",
    %({1..2, Comparable, "m"})              => "expected an Exception class for 'x', got Comparable(T)",
    %({1..2, Box, "m"})                     => "expected a non-generic Exception class for 'x', got Box(T)",
    %({1..2, Specific, "m"})                => "expected a non-generic Exception class for 'x', got Box(Int32)",
    %({1..2, Tag, "m"})                     => "expected an Exception class for 'x', got Tag",
    %({1..2, Byte, "m"})                    => "expected an Exception class for 'x', got UInt8",
    %({1..2, Holder, "m"})                  => "expected an Exception class for 'x', got Holder(T)",
    %({1..2, Int32, "m"})                   => "expected an Exception class for 'x', got Int32",
    %({1..2, MAX, "m"})                     => "expected an Exception class for 'x', got constant MAX",
    %({1..2, Missing, "m"})                 => "undefined constant Missing for 'x'",
    %({1..2, "m", ArgumentError})           => shape,
    %({1..2})                               => shape,
    %({1..2, ArgumentError, ArgumentError}) => shape,
    %({1..2, ArgumentError, " "})           => shape,
    %({1..2, " "})                          => shape,
    %({1..2, nil})                          => shape,
    %({1..2, 1})                            => shape,
    %({1..2, Box(Int32), "m"})              => shape,
    %({1..2, ArgumentError, "A", "B"})      => shape,
    %({:non_nil, "no"})                     => shape,
    %({MAX, "no"})                          => shape,
  }.each do |rule, message|
    it "refuses #{rule}" do
      declarations = "#{STUB_LIMITS}\nMAX = 2\nmodule Comparable(T)\nend\nclass Box(T) < Exception\nend\nclass Holder(T)\nend\n" \
                     "alias Specific = Box(Int32)\nenum Tag\nA\nend\nalias Byte = UInt8"
      expect_raises(Crystal::TypeException, message) { bound_in("#{declarations}\n@[Bounds(x: #{rule})]\ndef read(x : Int32)\nend") }
    end
  end

  it "refuses an exception class on the result" do
    assert_error "#{STUB_LIMITS}\n@[Bounds(returns: {1..2, ArgumentError})]\ndef read : Int32\n1\nend",
      "an exception class or rejection message only applies to parameters"
  end
end

describe "rejection message placeholders" do
  {
    "got %{value}"                    => ["got ", ""],
    "%{value}"                        => ["", ""],
    "%{value} is out"                 => ["", " is out"],
    "a %{value} b %{value}%{value} c" => ["a ", " b ", "", " c"],
    "100%% sure, got %{value}"        => ["100% sure, got ", ""],
    "literal %%{value}"               => ["literal %{value}"],
    "%%%{value}%%"                    => ["%", "%"],
    "quote \" slash \\ \#{x}"         => ["quote \" slash \\ \#{x}"],
  }.each do |message, parts|
    it "reads %% as a percent sign in #{message.inspect}" do
      bound_in(%(@[Bounds(x: {1..2, #{message.inspect}})]\ndef read(x : Int32)\nend)).list_of_message_parts.should eq(parts)
    end
  end

  {
    "50% off"       => "unsupported % sequence '% ' in the rejection message for 'x'; write %% for a percent sign",
    "got %"         => "unsupported % sequence '%' in the rejection message for 'x'; write %% for a percent sign",
    "got %d"        => "unsupported % sequence '%d' in the rejection message for 'x'; write %% for a percent sign",
    "got %<value>s" => "unsupported % sequence '%<' in the rejection message for 'x'; write %% for a percent sign",
    "got %{value"   => "unsupported % sequence '%{' in the rejection message for 'x'; write %% for a percent sign",
    "got %é"        => "unsupported % sequence '%é' in the rejection message for 'x'; write %% for a percent sign",
    "got %{port}"   => "unknown placeholder %{port} in the rejection message for 'x'; the only placeholder is %{value}",
    "got %{}"       => "unknown placeholder %{} in the rejection message for 'x'; the only placeholder is %{value}",
    "got %{Value}"  => "unknown placeholder %{Value} in the rejection message for 'x'; the only placeholder is %{value}",
    "%%%{value}%%%" => "unsupported % sequence '%' in the rejection message for 'x'; write %% for a percent sign",
  }.each do |message, error|
    it "refuses #{message.inspect}" do
      expect_raises(Crystal::TypeException, error) do
        bound_in(%(@[Bounds(x: {1..2, #{message.inspect}})]\ndef read(x : Int32)\nend))
      end
    end
  end
end

private def constant_value(declarations : String) : Number::Primitive
  program = top_level_semantic("#{STUB_LIMITS}\n#{declarations}").program
  Crystal::BoundsAnnotation::ConstantValue.new("x").evaluate(Crystal::Path.new("LIMIT"), program)
end

describe Crystal::BoundsAnnotation::ConstantValue do
  describe "#evaluate" do
    it "returns the number a constant holds, in the program's type" do
      value = constant_value("LIMIT = 4_096_u32 * 2")
      value.should eq(8192_u32)
      value.should be_a(UInt32)
    end

    context "at the boundary" do
      it "computes the last value of the type" do
        value = constant_value("LIMIT = Int32::MAX - 1 + 1")
        value.should eq(Int32::MAX)
        value.should be_a(Int32)
      end
    end

    context "just past the boundary" do
      it "refuses the first value past the type" do
        expect_raises(Crystal::TypeException, "cannot evaluate constant LIMIT for 'x': Arithmetic overflow") do
          constant_value("LIMIT = Int32::MAX - 1 + 2")
        end
      end
    end
  end
end

private STUB_WIDE = <<-CRYSTAL
  struct UInt128
    MAX = 340282366920938463463374607431768211455_u128
  end
  struct Slice(T)
  end
  alias Bytes = Slice(UInt8)
  CRYSTAL

describe "placement" do
  {
    "a lib type"                     => "lib LibSample\n@[Bounds(x: 1..2)]\ntype Handle = Int32\nend",
    "a lib fun"                      => "lib LibSample\n@[Bounds(x: 1..2)]\nfun read(x : Int32) : Int32\nend",
    "a top-level fun"                => "@[Bounds(x: 1..2)]\nfun read(x : Int32) : Int32\nx\nend",
    "an enum member before a method" => "enum Color\n@[Bounds(x: 1..2)]\nRed\ndef read(x : Int32)\nend\nend",
    "a lib union"                    => "lib LibSample\n@[Bounds(x: 1..2)]\nunion Value\nx : Int32\nend\nend",
    "a top-level local variable"     => "@[Bounds(x: 1..2)]\nlimit = 1",
    "a local variable in a method"   => "def read\n@[Bounds(x: 1..2)]\nlimit = 1\nend",
    "an include"                     => "module Mixin\nend\nclass Sample\n@[Bounds(x: 1..2)]\ninclude Mixin\nend",
    "an extend"                      => "module Mixin\nend\nclass Sample\n@[Bounds(x: 1..2)]\nextend Mixin\nend",
    "an enum member"                 => "enum Color\n@[Bounds(x: 1..2)]\nRed\nend",
    "a bare expression"              => "@[Bounds(x: 1..2)]\n1",
    "a call"                         => "def read\nend\n@[Bounds(x: 1..2)]\nread",
    "a proc literal"                 => "@[Bounds(x: 1..2)]\n->{ 1 }",
    "a macro"                        => "@[Bounds(x: 1..2)]\nmacro read\nend",
    "a parameter"                    => "def read(@[Bounds(x: 1..2)] x : Int32)\nend",
    "a class variable"               => "class Sample\n@[Bounds(x: 1..2)]\n@@count = 0\nend",
    "a class variable declaration"   => "class Sample\n@[Bounds(x: 1..2)]\n@@count : Int32 = 0\nend",
    "the end of a class body"        => "class Sample\ndef read\nend\n@[Bounds(x: 1..2)]\nend",
    "the end of a method body"       => "def read\n1\n@[Bounds(x: 1..2)]\nend",
    "the end of the file"            => "def read\nend\n@[Bounds(x: 1..2)]",
    "a top-level constant's value"   => "LIMIT = begin\n@[Bounds(x: 1..2)]\ny = 1\ny\nend",
    "a constant's value it reads"    => "LIMIT = begin\n@[Bounds(x: 1..2)]\n1\nend\np LIMIT",
    "a class constant's value"       => "class Holder\nSIZE = begin\n@[Bounds(x: 1..2)]\n1\nend\ndef size\nSIZE\nend\nend",
    "a declared constant's value"    => "LIMIT : Int32 = begin\n@[Bounds(x: 1..2)]\n1\nend",
    "a proc held in a constant"      => "F = ->(x : Int32) do\n@[Bounds(x: 1..2)]\ny = x\ny\nend",
  }.each do |place, code|
    it "rejects Bounds on #{place} in the top-level pass" do
      expect_raises(Crystal::CodeError, "@[Bounds] applies to methods") { top_level_semantic(code) }
    end
  end

  # The top-level pass checks every body once all declarations are known,
  # so the same error comes whether or not anything calls the body.
  {
    "a method body a redefinition replaces" => "def read\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\n2\nend",
    "a {% begin %} block in a method body"  => "def read\n{% begin %}\n@[Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "a {% if %} block in a method body"     => "def read\n{% if true %}\n@[Bounds(x: 1..2)]\n1\n{% end %}\nend",
    "a {% for %} block in a method body"    => "def read\n{% for i in [1] %}\n@[ Bounds ]\n1\n{% end %}\nend",
    "a method body written by a macro"      => "macro make\ndef read\n@[Bounds(x: 1..2)]\n1\nend\nend\nmake",
    "a global path in a method body"        => "def read\n@[::Bounds(x: 1..2)]\n1\nend",
    "a block in a method body"              => "def read\n[1].each do |i|\n@[Bounds(x: 1..2)]\ni\nend\nend",
    "a fun body"                            => "fun read : Int32\n@[Bounds(x: 1..2)]\n1\nend",
    "a global path with a space in a macro" => "def read\n{% begin %}\n@[:: Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "a global path across lines in a macro" => "def read\n{% if true %}\n@[::\n  Bounds]\n1\n{% end %}\nend",
    "a continued line in a macro"           => "def read\n{% begin %}\n@[ \\\n Bounds (x: 1..2)]\ny = 1\n{% end %}\nend",
  }.each do |place, code|
    it "rejects Bounds in #{place}, called or not" do
      expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic(code) }
      expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { semantic("#{code}\nread") }
    end
  end

  it "names the line of the annotation inside macro text" do
    error = expect_raises(Crystal::TypeException) { top_level_semantic("def read\n{% begin %}\n1\n  @[Bounds(x: 1..2)]\n{% end %}\nend") }
    {error.line_number, error.column_number}.should eq({4, 3})
  end

  it "names the line of an annotation a comment and a line break split in macro text" do
    error = expect_raises(Crystal::TypeException) { top_level_semantic("def read\n{% begin %}\n1\n  @[:: # limits\nBounds(x: 1..2)]\n{% end %}\nend") }
    {error.line_number, error.column_number}.should eq({4, 3})
  end

  it "keeps the annotation's text in a string inside a method body" do
    top_level_semantic(%(def read\n"@[Bounds(x: 1..2)]"\nend)).program.list_of_bounded_methods.should be_empty
  end

  it "accepts Bounds on an initializer with an instance-variable parameter and on a method that assigns an instance variable first" do
    {
      "class Server\n@[Bounds(port: 1..65_535)]\ndef initialize(@port : Int32)\nend\nend",
      "class Server\n@[Bounds(port: 1..65_535)]\ndef configure(port : Int32)\n@port = port\nend\nend",
      "class Server\n@[Bounds(port: 1..65_535)]\nprivate def configure(port : Int32)\n@port = port\nend\nend",
      "class Server\n@[Bounds(port: 1..65_535)]\ndef configure(port : Int32)\n@port = port\nend\ndef configure(port : Int32)\n@port = port\nend\nend",
    }.each do |code|
      top_level_semantic(code).program.list_of_bounded_methods.first.name.should_not be_empty
      assert_no_errors code
    end
  end

  it "refuses a key that names a splat parameter" do
    assert_error "@[Bounds(nums: 1..5)]\ndef sum_all(*nums : Int32)\nend", "'nums' is a splat parameter; @[Bounds] keys name ordinary parameters"
    assert_error "@[Bounds(opts: 1..5)]\ndef sum_all(**opts : Int32)\nend", "'opts' is a double splat parameter; @[Bounds] keys name ordinary parameters"
    assert_error "@[Bounds(block: 1..5)]\ndef sum_all(&block : Int32 -> Int32)\nend", "'block' is a block parameter; @[Bounds] keys name ordinary parameters"
    bound_in("@[Bounds(port: 1..2)]\ndef connect(*, port : Int32)\nend", "port").maximum.should eq(2)
  end
end

private STUB_FLOAT_MAX = <<-CRYSTAL
  struct Float32
    MAX = 3.40282347e+38_f32
  end
  CRYSTAL

describe "the float rule" do
  it "accepts a literal whose written value the field's width holds exactly" do
    bound_in("@[Bounds(x: -0.5..16777216)]\ndef read(x : Float32)\nend").maximum.should eq(16777216.0)
    bound_in("@[Bounds(x: 0.0..NEAR)]\ndef read(x : Float32)\nend".sub("NEAR", "0.100000001490116119384765625")).maximum.should eq(0.1_f32.to_f64)
    bound_in("@[Bounds(x: 0.0..NEAR)]\ndef read(x : Float64)\nend".sub("NEAR", "0.1000000000000000055511151231257827021181583404541015625")).maximum.should eq(0.1)
    bound_in("@[Bounds(x: [0.5, NEAR])]\ndef read(x : Float32)\nend".sub("NEAR", "0.100000001490116119384765625")).list_of_values.should eq([0.5, 0.1_f32.to_f64])
  end

  context "at the boundary" do
    it "accepts the largest and the smallest nonzero Float32 written exactly" do
      bound_in("@[Bounds(x: 0.0..3.4028234663852885981170418348451692544e38)]\ndef read(x : Float32)\nend").maximum.should eq(Float32::MAX.to_f64)
      bound_in("@[Bounds(x: 0.0..1.40129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-45)]\ndef read(x : Float32)\nend").maximum.should eq(Float32::MIN_SUBNORMAL.to_f64)
    end
  end

  context "just past the boundary" do
    {
      {"0.1", "Float64", "limit 0.1 for 'x : Float64' rounds at Float64 precision; the nearest Float64 value to write is 0.1000000000000000055511151231257827021181583404541015625"},
      {"0.1", "Float32", "limit 0.1 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 0.100000001490116119384765625"},
      {"16777217", "Float32", "limit 16777217 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 16777216.0"},
      {"1.0000000596046448", "Float32", "limit 1.0000000596046448 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 1.00000011920928955078125"},
      {"340282346638528859811704183484516925441_u128", "Float32", "limit 340282346638528859811704183484516925441_u128 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38"},
      {"7.00649232162408535461864791644958065640130970938257885878534141944895541342930300743319094181060791015625e-46", "Float32", "limit 7.00649232162408535461864791644958065640130970938257885878534141944895541342930300743319094181060791015625e-46 for 'x : Float32' underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
      {"1e-50", "Float32", "limit 1e-50 for 'x : Float32' underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
      {"0.#{"0" * 49}1", "Float32", "limit 0.#{"0" * 49}1 for 'x : Float32' underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
      {"1.0e-400", "Float64", "limit 1.0e-400 for 'x : Float64' underflows to 0.0 at Float64 precision; the nearest Float64 value to write is 0.0"},
      {"1.0e40", "Float32", "limit 1.0e40 for 'x : Float32' overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38"},
      {"1.0e400", "Float64", "limit 1.0e400 for 'x : Float64' overflows at Float64 precision; the nearest Float64 value to write is 1.797693134862315708"},
      # Exponents at and beyond the integer widths overflow or underflow the
      # same way.
      {"1e2147483647", "Float32", "limit 1e2147483647 for 'x : Float32' overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38"},
      {"1e-2147483650", "Float32", "limit 1e-2147483650 for 'x : Float32' underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
      {"1e9223372036854775807", "Float64", "limit 1e9223372036854775807 for 'x : Float64' overflows at Float64 precision; the nearest Float64 value to write is 1.797693134862315708"},
      {"10e9223372036854775807", "Float64", "limit 10e9223372036854775807 for 'x : Float64' overflows at Float64 precision"},
      {"1e9223372036854775808", "Float64", "limit 1e9223372036854775808 for 'x : Float64' overflows at Float64 precision"},
      {"1.0e-9223372036854775808", "Float64", "limit 1.0e-9223372036854775808 for 'x : Float64' underflows to 0.0 at Float64 precision; the nearest Float64 value to write is 0.0"},
      {"0.1e-9223372036854775808", "Float32", "limit 0.1e-9223372036854775808 for 'x : Float32' underflows to 0.0 at Float32 precision"},
    }.each do |literal, type, message|
      it "refuses the literal #{literal[0, 24]} on #{type}, naming the value to write" do
        expect_raises(Crystal::TypeException, message) { bound_in("@[Bounds(x: 0.0..#{literal})]\ndef read(x : #{type})\nend") }
      end
    end

    it "refuses a listed or exclusive end that rounds" do
      expect_raises(Crystal::TypeException, "limit 0.1 for 'x : Float32' rounds at Float32 precision") do
        bound_in("@[Bounds(x: [0.5, 0.1])]\ndef read(x : Float32)\nend")
      end
      expect_raises(Crystal::TypeException, "limit 0.1 for 'x : Float64' rounds at Float64 precision") do
        bound_in("@[Bounds(x: 0.0...0.1)]\ndef read(x : Float64)\nend")
      end
    end
  end

  it "takes a constant's value as the number the program stores in it" do
    bound_in("TENTH = 0.1\n@[Bounds(x: 0.0..TENTH)]\ndef read(x : Float64)\nend").maximum.should eq(0.1)
    bound_in("#{STUB_FLOAT_MAX}\n@[Bounds(x: 0.0..Float32::MAX)]\ndef read(x : Float32)\nend").maximum.should eq(Float32::MAX.to_f64)
    bound_in("LIMIT : Float32 = 0.1\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float32)\nend").maximum.should eq(0.1_f32.to_f64)
    bound_in("LIMIT : Float32 = 0.1\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float64)\nend").maximum.should eq(0.1_f32.to_f64)
    bound_in("LIMIT = 18014400656965632_i64\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float32)\nend").maximum.should eq(18014400656965632.0)
  end

  {
    {"TENTH = 0.1", "Float32", "limit TENTH = 0.1 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 0.100000001490116119384765625"},
    {"LIMIT = 1.0000000596046448", "Float32", "limit LIMIT = 1.0000000596046448 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 1.0"},
    {"LIMIT = 18014399583223809_i64", "Float32", "limit LIMIT = 18014399583223809 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 18014400656965632.0"},
    {"LIMIT = 18014399583223809_i64", "Float64", "limit LIMIT = 18014399583223809 for 'x : Float64' rounds at Float64 precision; the nearest Float64 value to write is 18014399583223808.0"},
    {"TINY : Float32 = 1e-50", "Float32", "limit TINY for 'x : Float32' holds 1e-50, which underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
    {"TINY : Float32 = 1e-50", "Float64", "limit TINY for 'x : Float64' holds 1e-50, which underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0"},
    {"TINY : Float32? = 1.0e-50", "Float64", "limit TINY for 'x : Float64' holds 1.0e-50, which underflows to 0.0 at Float32 precision"},
    {"TINY = 1.0e-50_f32", "Float64", "limit TINY for 'x : Float64' holds 1.0e-50_f32, which underflows to 0.0 at Float32 precision"},
    {"HUGE = 1.0e100_f32", "Float64", "limit HUGE for 'x : Float64' holds 1.0e100_f32, which overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38"},
    {"TINY = 1.0e-400", "Float64", "limit TINY for 'x : Float64' holds 1.0e-400, which underflows to 0.0 at Float64 precision; the nearest Float64 value to write is 0.0"},
    {"HUGE = 1.0e400", "Float64", "limit HUGE for 'x : Float64' holds 1.0e400, which overflows at Float64 precision"},
    {"NEG_HUGE : Float32 = -1.0e400", "Float32", "limit NEG_HUGE for 'x : Float32' holds -1.0e400, which overflows at Float32 precision; the nearest Float32 value to write is -3.4028234663852885981170418348451692544e38"},
    {"HUGE = 1.0e400", "Int32", "limit HUGE for 'x : Int32' holds 1.0e400, which overflows at Float64 precision"},
    {"BIG = 1e9223372036854775807", "Float64", "limit BIG for 'x : Float64' holds 1e9223372036854775807, which overflows at Float64 precision; the nearest Float64 value to write is 1.797693134862315708"},
    {"TINY = 1.0e-9223372036854775808", "Float32", "limit TINY for 'x : Float32' holds 1.0e-9223372036854775808, which underflows to 0.0 at Float64 precision"},
  }.each do |declarations, type, message|
    it "refuses #{declarations.inspect} on a #{type} field, naming the value to write" do
      name = declarations.split(/[ :=]/).first
      expect_raises(Crystal::TypeException, message) do
        bound_in("#{declarations}\n@[Bounds(x: 0..#{name})]\ndef read(x : #{type})\nend".sub("0..", type == "Int32" ? "0.." : "0.0.."))
      end
    end
  end
end

describe "declared constant types" do
  it "autocasts a literal into a nilable or union declared type" do
    bound_in("LIMIT : UInt8? = 255\n@[Bounds(x: 0..LIMIT)]\ndef read(x : UInt8)\nend").maximum.should eq(255)
    bound_in("alias MaybeByte = UInt8?\nLIMIT : MaybeByte = 255\n@[Bounds(x: 0..LIMIT)]\ndef read(x : UInt8)\nend").maximum.should eq(255)
    bound_in("LIMIT : Float32? = 1.5\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float64)\nend").maximum.should eq(1.5)
    # The program gives these constants Int64 and Float64.
    wide = constant_value("LIMIT : UInt8 | Int64 = 255")
    wide.should eq(255)
    wide.should be_a(Int64)
    mixed = constant_value("LIMIT : Int64 | Float64 = 3")
    mixed.should eq(3.0)
    mixed.should be_a(Float64)
    expect_raises(Crystal::TypeException, "cannot evaluate constant LIMIT for 'x': its value does not match its declared type UInt8?") do
      bound_in("LIMIT : UInt8? = 256\n@[Bounds(x: 0..LIMIT)]\ndef read(x : Int32)\nend")
    end
  end

  it "refuses a declared Float32 constant whose literal overflows Float32" do
    expect_raises(Crystal::TypeException, "limit LIMIT for 'x : Float32' holds 1.0e100, which overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38") do
      bound_in("LIMIT : Float32 = 1.0e100\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float32)\nend")
    end
    expect_raises(Crystal::TypeException, "limit LIMIT for 'x : Float64' holds 1.0e100, which overflows at Float32 precision") do
      bound_in("LIMIT : Float32 = 1.0e100\n@[Bounds(x: 0.0..LIMIT)]\ndef read(x : Float64)\nend")
    end
  end
end

describe "refusal messages" do
  {
    {"enum Color\nRed\nend", "c: ['a', 'b']", "c : Char", "allowed-value lists take String, Bool, integer or float values; 'c' is Char"},
    {"enum Color\nRed\nend", "c: [:a, :b]", "c : Symbol", "allowed-value lists take String, Bool, integer or float values; 'c' is Symbol"},
    {"enum Color\nRed\nend", "c: [Color::Red]", "c : Color", "allowed-value lists take String, Bool, integer or float values; 'c' is Color"},
    {"LIMIT = 1", "x: (1..2)", "x : Int32", "remove the parentheses around the rule for 'x'"},
    {"LIMIT = 1", "x: +LIMIT..LIMIT", "x : Int32", "a range end for 'x' must be a number literal, a constant path or a negated constant path, not +LIMIT; put the expression in its own constant"},
    {"LIMIT = 1", "x: 0..LIMIT - 1", "x : Int32", "a range end for 'x' must be a number literal, a constant path or a negated constant path, not LIMIT - 1; put the expression in its own constant"},
    {"LIMIT = 1", "x: (-10)..(-1)", "x : Int32", "a range end for 'x' must be a number literal, a constant path or a negated constant path, not (-10); put the expression in its own constant"},
    {"LIMIT = 1", "x: [1, LIMIT + 1]", "x : Int32", "a listed value for 'x' must be a literal, a constant path or a negated constant path, not LIMIT + 1; put the expression in its own constant"},
    {"LIMIT = 1", "x: 1..", "x : Int32", "'x' needs both range ends"},
    {"LIMIT = 1", "x: 0.0..", "x : Float64", "'x' needs both range ends"},
    {"LIMIT = 1", "x: 1..2", "x : T) forall T", "@[Bounds] needs a concrete type for 'x', not T"},
    {"LIMIT = 1", "x: 0..2", "x : Array(T)) forall T", "@[Bounds] needs a concrete type for 'x', not Array(T)"},
    {"LIMIT = 1", "x: 1..2", "x : typeof(1)", "@[Bounds] needs a concrete type for 'x', not typeof(1)"},
    {"LIMIT = 1", "x: 1..2", "x : typeof(1) | Nil", "@[Bounds] needs a concrete type for 'x', not typeof(1) | Nil"},
    {"LIMIT = 1", "x: 0..2", "x : Array(typeof(1))", "@[Bounds] needs a concrete type for 'x', not Array(typeof(1))"},
    {"LIMIT = 1", "x: :non_nil", "x : typeof(1).class", "@[Bounds] needs a concrete type for 'x', not typeof(1).class"},
    {"LIMIT = 1", "x: :non_nil", "x : typeof(1) -> Int32", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "x: :non_nil", "x : Int32 -> typeof(1)", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "x: :non_nil", "x : NamedTuple(a: Int32, b: typeof(1))", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "x: :non_nil", "x : T.class) forall T", "@[Bounds] needs a concrete type for 'x', not T.class"},
    {"LIMIT = 1", "x: :non_nil", "x : T -> Int32) forall T", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "x: :non_nil", "x : {a: T}) forall T", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "x: :non_nil", "x : Array(T.class)?) forall T", "@[Bounds] needs a concrete type for 'x', not "},
    {"LIMIT = 1", "from: 1..2", "from x : Int32", "use the internal name 'x', not 'from'"},
    {"LIMIT = 1", "x: 0.0..1.0", "x : Float", "@[Bounds] needs Float32 or Float64 for 'x', not the abstract Float"},
    {"LIMIT = 1", "b: 1..16", "b : Slice(Int8)", "a range applies to numbers, String characters, Array items or Bytes; 'b' is Slice(Int8)"},
    {"LIMIT = 1 / 0", "x: 0.0..LIMIT", "x : Float64", "limit LIMIT = Infinity for 'x : Float64' is not finite; the nearest Float64 value to write is 1.797693134862315708"},
    {"LIMIT = 0.0 / 0.0", "x: 0.0..LIMIT", "x : Float64", "limit LIMIT = NaN for 'x : Float64' is not finite and has no nearest Float64 value; write a finite number"},
    {"LIMIT = UInt128::MAX", "x: 0.0..LIMIT", "x : Float32", "limit LIMIT = #{UInt128::MAX} for 'x : Float32' overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38"},
  }.each do |declarations, rule, parameter, message|
    it "names the real reason for #{rule} on #{parameter}" do
      signature = parameter.includes?("forall") ? parameter : "#{parameter})"
      code = "#{STUB_WIDE}\n#{declarations}\n@[Bounds(#{rule})]\ndef read(#{signature}\nend"
      expect_raises(Crystal::TypeException, message) { bound_in(code, rule.split(':').first) }
    end
  end

  it "names a type parameter of the enclosing class" do
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'x', not T") do
      bound_in("class Box(T)\n@[Bounds(x: 1..2)]\ndef put(x : T)\nend\nend")
    end
    # A marker on a type parameter would promise more than every instance keeps.
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'item', not T") do
      bound_in("class Holder(T)\n@[Bounds(item: :non_nil)]\ndef put(item : T)\nend\nend", "item")
    end
  end

  it "leaves a type parameter reached any other way to the type lookup, which does not know it" do
    expect_raises(Crystal::TypeException, "undefined constant T") do
      bound_in("class Outer(T)\nclass Inner\n@[Bounds(x: :non_nil)]\ndef read(x : T) : Nil\nend\nend\nend")
    end
    expect_raises(Crystal::TypeException, "undefined constant T") do
      bound_in("class Box(T)\nalias Item = T\n@[Bounds(x: :non_nil)]\ndef take(x : Item) : Nil\nend\nend")
    end
  end

  it "reads a generic type written without its arguments as the abstract type it is: a marker applies, a range is refused by name" do
    bound_in("class Crate(T)\nend\n@[Bounds(x: :non_nil)]\ndef take(x : Crate) : Nil\nend").marker?.should be_true
    bound_in("class Crate(T)\n@[Bounds(x: :non_nil)]\ndef take(x : Crate) : Nil\nend\nend").marker?.should be_true
    expect_raises(Crystal::TypeException, "a range applies to numbers, String characters, Array items or Bytes; 'x' is Crate(T)") do
      bound_in("class Crate(T)\nend\n@[Bounds(x: 0..2)]\ndef take(x : Crate) : Nil\nend")
    end
  end
end

describe "exclusive ends" do
  it "accepts an exclusive end one past the type's maximum and refuses two past" do
    bound_in("@[Bounds(x: 0...256)]\ndef read(x : UInt8)\nend").maximum.should eq(255)
    named = bound_in("SIZE = 256\n@[Bounds(x: 0...SIZE)]\ndef read(x : UInt8)\nend")
    named.maximum.should eq(255)
    named.excluded_maximum.should eq(256)
    bound_in("@[Bounds(x: 0...2147483648)]\ndef read(x : String)\nend").maximum.should eq(Int32::MAX)
    bound_in("@[Bounds(x: 0...2147483648)]\ndef read(x : Array(UInt8))\nend").maximum.should eq(Int32::MAX)
    expect_raises(Crystal::TypeException, "the last value before 257 for 'x' is 256, outside 0..255") do
      bound_in("@[Bounds(x: 0...257)]\ndef read(x : UInt8)\nend")
    end
    expect_raises(Crystal::TypeException, "the last value before SIZE = 257 for 'x' is 256, outside 0..255") do
      bound_in("SIZE = 257\n@[Bounds(x: 0...SIZE)]\ndef read(x : UInt8)\nend")
    end
    expect_raises(Crystal::TypeException, "the last value before 2147483649 for 'x' is 2147483648, outside 0..2147483647") do
      bound_in("@[Bounds(x: 0...2147483649)]\ndef read(x : String)\nend")
    end
    expect_raises(Crystal::TypeException, "empty range for 'x'") { bound_in("@[Bounds(x: 0...0)]\ndef read(x : UInt8)\nend") }
    # The last value below which no integer exists: nothing to step down to.
    expect_raises(Crystal::TypeException, "empty range for 'x'") do
      bound_in("@[Bounds(x: -170141183460469231731687303715884105728_i128...-170141183460469231731687303715884105728_i128)]\ndef read(x : Int128)\nend")
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#end_visit_any" do
    it "refuses Bounds that no declaration takes" do
      expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("@[Bounds(x: 1..2)]\nlimit = 1") }
    end

    context "at the boundary" do
      it "keeps Bounds queued above a macro call that writes the method" do
        code = "macro reader(name)\ndef {{name.id}}(x : Int32)\nend\nend\n@[Bounds(x: 1..2)]\nreader read"
        top_level_semantic(code).program.list_of_bounded_methods.map(&.name).should eq(["read"])
      end
    end

    context "just past the boundary" do
      it "refuses Bounds above a call that is not a macro" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("def read\nend\n@[Bounds(x: 1..2)]\nread") }
      end
    end
  end

  describe "an annotation above something that is no method" do
    it "leaves other declared annotations to their own handling" do
      top_level_semantic("@[Deprecated]\nlimit = 1").program.list_of_bounded_methods.should be_empty
    end

    context "at the boundary" do
      it "allows Bounds directly above a def" do
        top_level_semantic("@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend").program.list_of_bounded_methods.size.should eq(1)
      end
    end

    context "just past the boundary" do
      it "refuses Bounds above a lib type" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") do
          top_level_semantic("lib LibSample\n@[Bounds(x: 1..2)]\ntype Handle = Int32\nend")
        end
      end

      it "refuses an alias of Bounds declared after the annotation" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("@[Later(x: 1..2)]\nlimit = 1\nalias Later = Bounds") }
      end

      it "leaves a namespace's own Bounds alone when it is declared after the annotation" do
        top_level_semantic("module Mine\nclass Row\n@[Bounds]\nend\nannotation Bounds\nend\nend").program.list_of_bounded_methods.should be_empty
      end

      it "leaves a name that is no annotation, above a local, to the pass that types it" do
        top_level_semantic("@[NoSuchAnnotation]\nlimit = 1").program.list_of_bounded_methods.should be_empty
        top_level_semantic("class Sample\nend\n@[Sample]\nlimit = 1").program.list_of_bounded_methods.should be_empty
      end
    end
  end

  describe "#drop_annotations" do
    it "drops a declared annotation without an error" do
      top_level_semantic("@[Deprecated]\n1").program.list_of_bounded_methods.should be_empty
    end

    context "at the boundary" do
      it "drops nothing above a def in a method body pass" do
        top_level_semantic("class Server\n@[Bounds(port: 1..2)]\ndef initialize(@port : Int32)\nend\nend").program.list_of_bounded_methods.size.should eq(1)
      end
    end

    context "just past the boundary" do
      it "refuses Bounds dropped at the top level" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("@[Bounds(x: 1..2)]\nlimit = 1") }
      end

      it "drops an unknown annotation unread" do
        top_level_semantic("@[NoSuchAnnotation]\n1").program.list_of_bounded_methods.should be_empty
      end
    end
  end

  describe "#check_unclaimed_annotations" do
    it "accepts a file whose annotations were all taken" do
      top_level_semantic("@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend\n").program.list_of_bounded_methods.size.should eq(1)
    end

    context "at the boundary" do
      it "accepts a declared annotation left at the end of the file" do
        top_level_semantic("def read\nend\n@[Deprecated]").program.list_of_bounded_methods.should be_empty
      end
    end

    context "just past the boundary" do
      it "refuses Bounds left at the end of the file" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("def read\nend\n@[Bounds(x: 1..2)]") }
      end

      it "drops an unknown annotation left at the end of the file" do
        top_level_semantic("def read\nend\n@[NoSuchAnnotation]").program.list_of_bounded_methods.should be_empty
      end
    end
  end
end

describe Crystal::TopLevelVisitor do
  describe "#visit_enum_member" do
    it "keeps members without annotations" do
      top_level_semantic("enum Color\nRed\nGreen\nend").program.types["Color"].types.keys.should contain("Green")
    end

    context "at the boundary" do
      it "allows Bounds on a method inside an enum" do
        top_level_semantic("enum Color\nRed\n@[Bounds(x: 1..2)]\ndef self.pick(x : Int32)\nend\nend").program.list_of_bounded_methods.size.should eq(1)
      end
    end

    context "just past the boundary" do
      it "refuses Bounds above a member" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { top_level_semantic("enum Color\n@[Bounds(x: 1..2)]\nRed\nend") }
      end
    end
  end
end

describe Crystal::BoundsAnnotation do
  describe "#marker?" do
    it "is true for a nilability marker alone" do
      bound_in("@[Bounds(x: :nilable)]\ndef read(x : Int32?)\nend").marker?.should be_true
    end

    context "at the boundary" do
      it "is false for a single-value range" do
        bound_in("@[Bounds(x: 0..0)]\ndef read(x : Int32?)\nend").marker?.should be_false
      end
    end

    context "just past the boundary" do
      it "is false for a one-value list" do
        bound_in("@[Bounds(x: [0])]\ndef read(x : Int32?)\nend").marker?.should be_false
      end
    end
  end
end

private alias FloatLimit = Crystal::BoundsAnnotation::FloatLimit
private alias Digits = Crystal::BoundsAnnotation::FloatLimit::Digits

describe Crystal::BoundsAnnotation::FloatLimit do
  describe ".read" do
    it "keeps a written value the width holds" do
      FloatLimit.read("0.5", true).value.should eq(0.5)
    end

    context "at the boundary" do
      it "accepts Float32::MAX written exactly" do
        FloatLimit.read("340282346638528859811704183484516925440", true).accepted?.should be_true
      end
    end

    context "just past the boundary" do
      it "refuses the next integer, which rounds back to Float32::MAX" do
        limit = FloatLimit.read("340282346638528859811704183484516925441", true)
        limit.accepted?.should be_false
        limit.problem.should eq(FloatLimit::Problem::Rounds)
        limit.value.should eq(Float32::MAX.to_f64)
      end
    end
  end

  describe ".of" do
    it "accepts the value a Float32 constant holds" do
      FloatLimit.of(0.1_f32, true).value.should eq(0.1_f32.to_f64)
    end

    context "at the boundary" do
      it "accepts Float32::MAX held as a Float64" do
        FloatLimit.of(Float32::MAX.to_f64, true).accepted?.should be_true
      end
    end

    context "just past the boundary" do
      it "refuses the next Float64, which Float32 cannot hold" do
        limit = FloatLimit.of(Float32::MAX.to_f64.next_float, true)
        limit.accepted?.should be_false
        limit.problem.should eq(FloatLimit::Problem::Rounds)
      end
    end
  end

  describe "#explanation" do
    it "names the nearest value to write" do
      FloatLimit.read("0.1", true).explanation.should eq("rounds at Float32 precision; the nearest Float32 value to write is 0.100000001490116119384765625")
    end

    context "at the boundary" do
      it "names the smallest nonzero Float32 as exactly representable" do
        smallest = "1.40129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-45"
        FloatLimit.read(smallest, true).explanation.should eq("is exactly representable at Float32 precision; the nearest Float32 value to write is #{smallest}")
      end
    end

    context "just past the boundary" do
      it "calls half the smallest nonzero Float32 an underflow, and NaN a value with no nearest" do
        half = "7.00649232162408535461864791644958065640130970938257885878534141944895541342930300743319094181060791015625e-46"
        limit = FloatLimit.read(half, true)
        limit.accepted?.should be_false
        limit.explanation.should eq("underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0")
        FloatLimit.of(Float64::NAN, false).explanation.should eq("is not finite and has no nearest Float64 value; write a finite number")
      end
    end
  end
end

describe Crystal::BoundsAnnotation::FloatLimit::Digits do
  describe ".new" do
    it "keeps the sign, the digits and the exponent it is given" do
      digits = Digits.new(true, "125", -2_i64)
      digits.negative?.should be_true
      digits.digits.should eq("125")
      digits.exponent.should eq(-2_i64)
    end

    context "at the boundary" do
      it "keeps an exponent at half of Int64 either way" do
        Digits.new(false, "1", Int64::MAX // 2).exponent.should eq(Int64::MAX // 2)
        Digits.new(false, "1", Int64::MIN // 2).exponent.should eq(Int64::MIN // 2)
      end
    end

    context "just past the boundary" do
      it "holds an exponent beyond half of Int64 at that half, so the digit count added to it fits" do
        huge = Digits.new(false, "1", Int64::MAX)
        huge.exponent.should eq(Int64::MAX // 2)
        huge.at_least_one?.should be_true
        huge.to_literal.should eq("1.0e#{Int64::MAX // 2}")
        tiny = Digits.new(false, "1", Int64::MIN)
        tiny.exponent.should eq(Int64::MIN // 2)
        tiny.at_least_one?.should be_false
        tiny.to_literal.should eq("1.0e#{Int64::MIN // 2}")
      end
    end
  end

  describe ".parse" do
    it "reads sign, digits and exponent" do
      Digits.parse("-12.50e1").should eq(Digits.new(true, "125", 0_i64))
    end

    context "at the boundary" do
      it "reads every zero as the same value" do
        [Digits.parse("0.0"), Digits.parse("-0"), Digits.parse("0e99")].uniq.size.should eq(1)
      end
    end

    context "just past the boundary" do
      it "tells one tenth from the nearest Float64" do
        (Digits.parse("0.1") == Digits.parse("0.10")).should be_true
        (Digits.parse("0.1") == Digits.parse("0.1000000000000000055511151231257827021181583404541015625")).should be_false
      end
    end
  end

  describe ".of" do
    it "gives every digit of a float" do
      Digits.of(0.1).should eq(Digits.parse("0.1000000000000000055511151231257827021181583404541015625"))
    end

    context "at the boundary" do
      it "reads Float64::MAX and the smallest subnormal" do
        Digits.of(Float64::MAX).at_least_one?.should be_true
        Digits.of(Float64::MIN_SUBNORMAL).digits.size.should eq(751)
      end
    end

    context "just past the boundary" do
      it "differs from the shortest spelling of the same float" do
        (Digits.of(0.1) == Digits.parse(0.1.to_s)).should be_false
      end
    end
  end

  describe "#at_least_one?" do
    it "is true for 12" do
      Digits.parse("12").at_least_one?.should be_true
    end

    context "at the boundary" do
      it "is true for 1" do
        Digits.parse("1.000").at_least_one?.should be_true
      end
    end

    context "just past the boundary" do
      it "is false below 1 and for zero" do
        Digits.parse("0.999").at_least_one?.should be_false
        Digits.parse("0").at_least_one?.should be_false
      end
    end
  end

  describe "#to_s" do
    it "writes digits and a power of ten that a float parser reads" do
      Digits.parse("12.5").to_s.should eq("125e-1")
    end

    context "at the boundary" do
      it "writes zero" do
        Digits.parse("-0.0").to_s.should eq("0e0")
      end
    end

    context "just past the boundary" do
      it "keeps the sign of a negative value" do
        Digits.parse("-0.5").to_s.should eq("-5e-1")
        Digits.parse("-0.5").to_s.starts_with?('5').should be_false
      end
    end
  end

  describe "#to_literal" do
    it "writes a Crystal float literal" do
      Digits.of(0.1_f32.to_f64).to_literal.should eq("0.100000001490116119384765625")
    end

    context "at the boundary" do
      it "writes 21 integer digits and 5 leading zeros in plain form" do
        Digits.parse("1e20").to_literal.should eq("100000000000000000000.0")
        Digits.parse("1e-6").to_literal.should eq("0.000001")
      end
    end

    context "just past the boundary" do
      it "switches to an exponent one digit further" do
        Digits.parse("1e21").to_literal.should eq("1.0e21")
        Digits.parse("1e-7").to_literal.should eq("1.0e-7")
        Digits.parse("1e21").to_literal.includes?("000").should be_false
      end
    end
  end
end

# The annotation starts the parser read in the macro text of *code*: the
# path of each as written.
private class CollectAnnotationHeads < Crystal::Visitor
  getter list_of_heads = [] of Crystal::MacroAnnotationHead

  def visit(node : Crystal::MacroLiteral) : Bool
    node.list_of_annotation_heads.try { |list_of_heads| @list_of_heads.concat(list_of_heads) }
    false
  end

  def visit(node : Crystal::ASTNode) : Bool
    true
  end
end

private def annotation_heads(code : String) : Array(String)
  collector = CollectAnnotationHeads.new
  parse(code).accept(collector)
  collector.list_of_heads.map(&.path.to_s)
end

# The `@[` starts the lexer lists for each macro literal token of *text*, as
# {offset in the token, line, column}.
private def macro_literal_tokens(text : String) : Array(Array({UInt32, Int32, Int32}))
  lexer = Crystal::Lexer.new(text)
  state = Crystal::Token::MacroState.default
  list_of_tokens = [] of Array({UInt32, Int32, Int32})
  loop do
    token = lexer.next_macro_token(state, false)
    break if token.type.eof? || token.type.macro_end?
    state = token.macro_state
    next unless token.type.macro_literal?
    list_of_tokens << lexer.list_of_macro_annotation_starts.map { |start| {start.offset.to_u32, start.line_number, start.column_number} }
  end
  list_of_tokens
end

describe Crystal::Lexer do
  describe "#next_macro_token" do
    it "lists where @[ is code in macro text" do
      macro_literal_tokens("y = 1\n  @[Bounds(x: 1..2)]\n").should eq([[{8, 2, 3}]])
    end

    context "at the boundary" do
      it "X4: counts unsigned bytes from zero through the last possible @[ in a long token" do
        # Four ASCII bytes followed by 32,766 two-byte characters put the
        # last start one byte beyond UInt16::MAX.
        prefix = "@[A]#{"é" * 32_766}"
        text = "#{prefix}@["
        lexer = Crystal::Lexer.new(text)
        lexer.next_macro_token(Crystal::Token::MacroState.default, false)
        starts = lexer.list_of_macro_annotation_starts
        starts.first.offset.class.should eq(UInt32)
        starts.map(&.offset).should eq([0_u32, 65_536_u32])
        macro_literal_tokens("#{text}x").first.last.should eq({65_536_u32, 1, 32_771})
        macro_literal_tokens("#{prefix}@").should eq([[{0_u32, 1, 1}]])
      end

      it "lists every @[ of one token, and one that ends the text" do
        macro_literal_tokens("@[A] @[B]").should eq([[{0, 1, 1}, {5, 1, 6}]])
        macro_literal_tokens("x @[").should eq([[{2, 1, 3}]])
      end

      it "lists none inside a string, a percent literal, a heredoc or a comment, and lists the code after a comment's line" do
        macro_literal_tokens(%("@[Bounds]"\n)).flatten.should be_empty
        macro_literal_tokens("%(@[Bounds])\n").flatten.should be_empty
        macro_literal_tokens("<<-TEXT\n@[Bounds]\nTEXT\n").flatten.should be_empty
        macro_literal_tokens("# @[Bounds]\n").flatten.should be_empty
        macro_literal_tokens("y = 1 # @[Bounds]\n").flatten.should be_empty
        macro_literal_tokens("# @[Bounds]\n@[Mark]\n").flatten.should eq([{0, 2, 1}])
      end
    end

    context "just past the boundary" do
      it "lists none for @ without [ and refuses text whose string never ends" do
        macro_literal_tokens("@count = 1\n").flatten.should be_empty
        expect_raises(Crystal::SyntaxException) { parse(%(macro make\n"@[Bounds]\nend)) }
      end
    end
  end
end

describe Crystal::Parser do
  describe "#parse_annotation" do
    it "parses Bounds above a def" do
      parse("@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend").should be_a(Crystal::Expressions)
    end

    context "at the boundary" do
      it "parses an annotation inside a method body, whatever it names" do
        parse("def read\n@[Other]\n1\nend").should be_a(Crystal::Def)
        parse("def read\n@[Bounds]\n1\nend").should be_a(Crystal::Def)
      end
    end

    context "just past the boundary" do
      it "refuses an annotation without a name" do
        expect_raises(Crystal::SyntaxException) { parse("@[]\ndef read\nend") }
      end
    end
  end

  describe "#read_annotation_head" do
    it "reads the path an annotation starts with" do
      Crystal::Parser.new("@[Bounds(x: 1..2)]").read_annotation_head.to_s.should eq("Bounds")
    end

    context "at the boundary" do
      it "reads a path across the spaces, comments and line breaks an annotation allows, up to ( or ]" do
        Crystal::Parser.new("@[ :: # limits\n Mine::Bounds ]").read_annotation_head.to_s.should eq("::Mine::Bounds")
        Crystal::Parser.new("@[ \\\n Bounds (x: 1)]").read_annotation_head.to_s.should eq("Bounds")
      end

      it "reads nothing from a start the text ends inside, and says the text ended" do
        reader = Crystal::Parser.new("@[:: ")
        reader.read_annotation_head.should be_nil
        reader.text_ended?.should be_true
      end
    end

    context "just past the boundary" do
      it "reads nothing from text that is no annotation start, which a whole parse refuses" do
        reader = Crystal::Parser.new("@[1]")
        reader.read_annotation_head.should be_nil
        reader.text_ended?.should be_false
        Crystal::Parser.new("@count").read_annotation_head.should be_nil
        expect_raises(Crystal::SyntaxException) { parse("@[1]\ndef read\nend") }
      end
    end
  end

  describe "#parse_def" do
    it "marks a method whose body holds an annotation" do
      parse("def read\n@[Other]\n1\nend").as(Crystal::Def).holds_an_annotation?.should be_true
    end

    context "at the boundary" do
      it "marks a method for an annotation on a parameter or in its macro text" do
        parse("def read(@[Other] x)\nend").as(Crystal::Def).holds_an_annotation?.should be_true
        parse("def read\n{% begin %}\n@[Other]\n{% end %}\nend").as(Crystal::Def).holds_an_annotation?.should be_true
      end

      it "leaves a method unmarked for an annotation above it, or one written in a string" do
        parse("@[Other]\ndef read\n1\nend").as(Crystal::Expressions).expressions.last.as(Crystal::Def).holds_an_annotation?.should be_false
        parse(%(def read\n"@[Other]"\nend)).as(Crystal::Def).holds_an_annotation?.should be_false
      end
    end

    context "just past the boundary" do
      it "refuses a method whose body never ends" do
        expect_raises(Crystal::SyntaxException) { parse("def read\n@[Other]\n1") }
      end
    end
  end

  describe "#parse_macro" do
    it "marks a macro whose text starts an annotation" do
      parse("macro make\n@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend\nend").as(Crystal::Macro).holds_an_annotation?.should be_true
    end

    context "at the boundary" do
      it "leaves a macro unmarked when its text starts none, or holds one in a comment only" do
        parse("macro make\ndef read\nend\nend").as(Crystal::Macro).holds_an_annotation?.should be_false
        parse("macro make\n# @[Bounds(x: 1..2)]\nend").as(Crystal::Macro).holds_an_annotation?.should be_false
        parse("macro make\nend").as(Crystal::Macro).holds_an_annotation?.should be_false
      end
    end

    context "just past the boundary" do
      it "refuses a macro whose text never ends" do
        expect_raises(Crystal::SyntaxException) { parse("macro make\n@[Bounds(x: 1..2)]") }
      end
    end
  end

  describe "#parse_macro_body" do
    it "X4: keeps the heads on both sides of a nested macro control and at the final end" do
      annotation_heads("macro mark\n{% if true %}\n@[A]\n{% else %}\n@[B]\n{% end %}\n@[C]\nend").should eq(["A", "B", "C"])
    end

    it "records the annotation a macro block in a method body starts" do
      annotation_heads("def read\n{% begin %}\n@[Bounds(x: 1..2)]\n{% end %}\nend").should eq(["Bounds"])
    end

    context "at the boundary" do
      it "records nothing for Bounds text that is no annotation: a bare name, a string, a comment" do
        annotation_heads("def read\n{% begin %}\nBounds\n{% end %}\nend").should be_empty
        annotation_heads(%(def read\n{% begin %}\n"@[Bounds(x: 1..2)]"\n{% end %}\nend)).should be_empty
        annotation_heads("def read\n{% begin %}\n# @[Bounds(x: 1..2)]\n{% end %}\nend").should be_empty
        annotation_heads("def read\n{% if false %}\n# see @[\nBounds(1)\n{% end %}\n1\nend").should be_empty
      end

      it "reads one annotation across a comment, a line break, and a macro block inside a comment" do
        annotation_heads("def read\n{% begin %}\n@[:: # limits\nBounds(x: 1..2)]\n{% end %}\nend").should eq(["::Bounds"])
        annotation_heads("def read\n{% begin %}\n@[:: # test {% if false %}ok{% end %}\nBounds(x: 1..2)]\n{% end %}\nend").should eq(["::Bounds"])
        annotation_heads("def read\n{% begin %}\n@[:: # use Bounds(x: 1..2) on the method\nDeprecated]\n{% end %}\nend").should eq(["::Deprecated"])
      end

      it "records no start whose name a macro expression or a macro block builds" do
        annotation_heads(%(def read\n{% begin %}\n@[{{ "Bounds".id }}(x: 1..2)]\n{% end %}\nend)).should be_empty
        annotation_heads("def read\n{% begin %}\n@[{% if true %}Bounds{% end %}]\n{% end %}\nend").should be_empty
        annotation_heads(%(def read\n{% begin %}\n@[Mine::{{ "Bounds".id }}]\n{% end %}\nend)).should be_empty
      end

      it "keeps the annotation read before a macro expression or a nested block that follows it" do
        annotation_heads("def read\n{% begin %}\n@[Bounds(x: 1..2)]\ny = {{ 1 }}\n{% end %}\nend").should eq(["Bounds"])
        annotation_heads("def read\n{% begin %}\n@[Bounds(x: 1..2)]\n{% if true %}\ny = 1\n{% end %}\n{% end %}\nend").should eq(["Bounds"])
        annotation_heads("def read\n{% begin %}\n@[Bounds({{ 1 }}: 1..2)]\n{% end %}\nend").should eq(["Bounds"])
      end

      it "forgets an annotation start left open where a macro's text ends: the next macro's text does not finish it" do
        # `@[::` goes on after a comment and a line break, so the start is
        # still open where the first macro's text ends.
        annotation_heads("macro one\n@[:: # limits\nBounds(x: 1..2)]\nend").should eq(["::Bounds"])
        annotation_heads("macro first\n@[:: # limits\nend\nmacro second\nBounds(x: 1..2)]\nend").should be_empty
        annotation_heads("macro first\n@[:: # limits\nend\nmacro second\n@[Bounds(x: 1..2)]\nend").should eq(["Bounds"])
      end
    end

    context "just past the boundary" do
      it "refuses a macro block that never ends" do
        expect_raises(Crystal::SyntaxException) { parse("def read\n{% begin %}\n@[Bounds]\nend") }
      end
    end
  end
end

describe Crystal::TopLevelVisitor do
  describe "#type_assign" do
    it "declares a constant whose value holds no annotation" do
      top_level_semantic("LIMIT = begin\ny = 1\ny\nend").program.types["LIMIT"].should be_a(Crystal::Const)
    end

    context "at the boundary" do
      it "keeps another annotation inside a constant's value legal" do
        top_level_semantic("LIMIT = begin\n@[Deprecated]\ny = 1\ny\nend").program.types["LIMIT"].should be_a(Crystal::Const)
      end
    end

    context "just past the boundary" do
      it "refuses Bounds inside a constant's value" do
        expect_raises(Crystal::CodeError, "@[Bounds] applies to methods") { top_level_semantic("LIMIT = begin\n@[Bounds(x: 1..2)]\ny = 1\ny\nend") }
      end
    end
  end
end

# The #442 case book (CASES.md in the PR's evidence folder): one example per
# case the compiler decides, named with the case id. Every case is an
# ordinary example. A case the language's own rules put out of reach is a
# documented limit, and its example pins the limit (DECISIONS.md in the same
# folder gives the reasoning).
private CASE_PLACEMENT = "@[Bounds] applies to methods. Name the parameters on the method annotation"

# What one pass makes of a case: "compiles", or the message of the error
# it stops at (the innermost one, when the error comes from a method the
# program calls).
private def case_outcome(& : ->) : String
  yield
  "compiles"
rescue error : Crystal::CodeError
  message = error.message
  while error.is_a?(Crystal::TypeException) && (inner = error.inner)
    error = inner
    message = inner.message || message
  end
  message.to_s
end

# The outcome of the top-level pass (`crystal docs` stops there), of the
# same pass with docs on, and of the whole semantic pass (`crystal build`
# runs it), each cut to *message* when it contains it.
private def case_outcomes(code : String, message : String = CASE_PLACEMENT) : Array(String)
  [
    case_outcome { top_level_semantic(code) },
    case_outcome { top_level_semantic(code, wants_doc: true) },
    case_outcome { semantic(code) },
  ].map { |text| text.includes?(message) ? message : text }
end

# A macro whose text writes a bounded method, and one whose text builds an
# annotation's name, each with what a call inside an uncalled body makes of
# it. Both are legal to call outside a body.
private MARK_MACROS = {
  "writes Bounds" => {"macro mark(name)\n@[Bounds(x: 1..2)]\ndef marked(x : Int32)\nend\nend\nmark(1)\n", CASE_PLACEMENT},
  "builds a name" => {"macro mark(name)\n@[{{ name }}]\ndef marked\nend\nend\nmark(Deprecated)\n", "compiles"},
}

describe "a call without a receiver that shares a macro's name" do
  MARK_MACROS.each do |kind, (mark_macro, outcome)|
    # Each program calls a method; the macro never runs inside a body.
    {
      "an instance method"                                 => "class Foo\ndef mark(name)\nname\nend\ndef go\nmark(1)\nend\nend\nFoo.new.go",
      "a getter"                                           => "class Foo\ndef initialize(@mark : Int32)\nend\ndef mark\n@mark\nend\ndef go\nmark\nend\nend\nFoo.new(1).go",
      "an inherited method"                                => "class Base\ndef mark(name)\nname\nend\nend\nclass Foo < Base\ndef go\nmark(1)\nend\nend\nFoo.new.go",
      "an included method"                                 => "module Marks\ndef mark(name)\nname\nend\nend\nclass Foo\ninclude Marks\ndef go\nmark(1)\nend\nend\nFoo.new.go",
      "a class method, from a class method"                => "class Foo\ndef self.mark(name)\nname\nend\ndef self.go\nmark(1)\nend\nend\nFoo.go",
      "a method of the type that includes it"              => "module Runs\ndef go\nmark(1)\nend\nend\nclass Foo\ninclude Runs\ndef mark(name)\nname\nend\nend\nFoo.new.go",
      "a class method of the type it extends"              => "module Runs\ndef go\nmark(1)\nend\nend\nclass Foo\nextend Runs\ndef self.mark(name)\nname\nend\nend\nFoo.go",
      "a method of the only subclass"                      => "abstract class Base\ndef go\nmark(1)\nend\nend\nclass Foo < Base\ndef mark(name)\nname\nend\nend\nFoo.new.go",
      "a class method of the only subclass"                => "abstract class Base\ndef self.go\nmark(1)\nend\nend\nclass Foo < Base\ndef self.mark(name)\nname\nend\nend\nFoo.go",
      "a method of a generic subclass"                     => "abstract class Base(T)\ndef go\nmark(1)\nend\nend\nclass Foo(U) < Base(U)\ndef mark(name)\nname\nend\nend\nFoo(Int32).new.go",
      "a method the block of super runs with"              => "class Row\ndef mark(name)\nname\nend\nend\nclass Table\ndef rows(&)\nwith Row.new yield\nend\nend\nclass Wide < Table\ndef rows(&)\nsuper { mark(1) }\nend\nend\nWide.new.rows { 1 }",
      "a method the block of super(...) runs with"         => "class Row\ndef mark(name)\nname\nend\nend\nclass Table\ndef rows(size, &)\nwith Row.new yield\nend\nend\nclass Wide < Table\ndef rows(size, &)\nsuper(size: size) { mark(1) }\nend\nend\nWide.new.rows(1) { 1 }",
      "a method the block of previous_def runs with"       => "class Row\ndef mark(name)\nname\nend\nend\ndef rows(&)\nwith Row.new yield\nend\ndef rows(&)\nprevious_def { mark(1) }\nend\nrows { 1 }",
      "a method a block runs with, through a macro"        => "class Row\ndef mark(name)\nname\nend\nend\nmacro run_it\nwith Row.new yield\nend\ndef rows(&)\nrun_it\nend\ndef go\nrows { mark(1) }\nend\ngo",
      "a method a block runs with, through a type's macro" => "class Row\ndef mark(name)\nname\nend\nend\nclass Table\nmacro run_it\nwith Row.new yield\nend\ndef rows(&)\nrun_it\nend\nend\ndef go\nTable.new.rows { mark(1) }\nend\ngo",
      "a method a block runs with, through an expression"  => "class Row\ndef mark(name)\nname\nend\nend\ndef rows(&)\n{{ \"with Row.new yield\".id }}\nend\ndef go\nrows { mark(1) }\nend\ngo",
      "a method of the object a block runs with"           => "class Foo\ndef mark(name)\nname\nend\nend\ndef configure(&)\nwith Foo.new yield\nend\ndef go\nconfigure { mark(1) }\nend\ngo",
    }.each do |place, code|
      it "PL36: is left alone when it reaches #{place} (#{kind})" do
        case_outcomes("#{mark_macro}#{code}").should eq(["compiles"] * 3)
      end
    end

    it "PL37: is a call to the macro when only a class method hides the macro from an instance method (#{kind})" do
      code = "#{mark_macro}class Foo\ndef self.mark(name)\nname\nend\ndef go\nmark(Deprecated)\nend\nend\n"
      case_outcomes(code).should eq([outcome] * 3)
    end

    it "is a call to the macro when only an instance method hides the macro from a class method (#{kind})" do
      code = "#{mark_macro}class Foo\ndef mark(name)\nname\nend\ndef self.go\nmark(Deprecated)\nend\nend\n"
      case_outcomes(code).should eq([outcome] * 3)
    end

    it "is a call to the macro in a module's method when every type that includes it reaches the macro (#{kind})" do
      code = "#{mark_macro}module Runs\ndef go\nmark(Deprecated)\nend\nend\nclass Foo\ninclude Runs\nend\n"
      case_outcomes(code).should eq([outcome] * 3)
    end

    it "PL46: is left alone when it reaches a private method of the file (#{kind})" do
      code = "#{mark_macro}private def mark(name)\nname\nend\n"
      case_outcomes("#{code}private def go\nmark(1)\nend\ngo").should eq(["compiles"] * 3)
      case_outcomes("#{code}private def go\nmark(1)\nend").should eq(["compiles"] * 3)
    end
  end

  # Found by comparing the code of ordinary programs with the base compiler's.
  it "PL41: creates the types aliases name in the order the program declares them" do
    aliases = "alias First = Tuple(Int8, Int8)\nalias Second = Tuple(Int16, Int16)\n"
    call = "def read\nSecond.make(1) { 2 }\nend"
    [aliases, "#{aliases}#{call}", "#{MARK_MACROS["builds a name"][0]}#{aliases}#{call}"].each do |code|
      list_of_names = top_level_semantic(code).program.tuple.generic_types.values.map(&.to_s)
      list_of_names.select(&.in?("Tuple(Int8, Int8)", "Tuple(Int16, Int16)")).should eq(["Tuple(Int8, Int8)", "Tuple(Int16, Int16)"])
    end
  end

  it "PL45: leaves an alias unresolved for a call that shares the name of a macro that writes another annotation" do
    aliases = "alias First = Tuple(Int8, Int8)\nalias Second = Tuple(Int16, Int16)\n"
    ["@[{{ name }}]", "@[Deprecated]"].each do |written|
      code = "macro mark(name)\n#{written}\ndef marked\nend\nend\nmark(Deprecated)\n#{aliases}def read\nSecond.mark(1)\nend"
      list_of_names = top_level_semantic(code).program.tuple.generic_types.values.map(&.to_s)
      list_of_names.select(&.in?("Tuple(Int8, Int8)", "Tuple(Int16, Int16)")).should eq(["Tuple(Int8, Int8)", "Tuple(Int16, Int16)"])
    end
  end

  it "PL41: finds a macro through an alias that resolves" do
    case_outcomes("class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend\nalias Named = Holder\ndef read\nNamed.limits\nend").should eq([CASE_PLACEMENT] * 3)
  end

  it "PL38: a module's or parent's method may call a name only the including type or the subclass has" do
    mark_macro = MARK_MACROS["writes Bounds"][0]
    case_outcomes("#{mark_macro}module Runs\ndef go\nmark(1)\nend\nend\nclass Foo\ninclude Runs\ndef mark(name)\nname\nend\nend\nFoo.new.go").should eq(["compiles"] * 3)
    case_outcomes("#{mark_macro}abstract class Base\ndef go\nmark(1)\nend\nend\nclass Foo < Base\ndef mark(name)\nname\nend\nend\nFoo.new.go").should eq(["compiles"] * 3)
  end

  it "is checked where the compiler types it when another type may answer it" do
    code = "macro mark\n@[Bounds(x: 1..2)]\ny = 1\nend\nclass Base\ndef go\nmark\n1\nend\nend\nclass Foo < Base\ndef mark\n1\nend\nend\n"
    case_outcomes(code).should eq(["compiles"] * 3)
    case_outcomes("#{code}Foo.new.go").should eq(["compiles"] * 3)
    case_outcomes("#{code}Base.new.go").should eq(["compiles", "compiles", CASE_PLACEMENT])
  end
end

# Only the main pass knows the object a block runs `with`, so it checks every
# macro call in a block. What is written out in a block is checked early.
describe "a call inside a block" do
  limits = "macro limits(x = 1)\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef run(x = 1, &)\nyield\nend\n"
  text_yield = "class Items\ndef each(&)\n{% if true %}\nyield 1\n{% end %}\nend\nend\n"

  {
    "PL42 limit: a macro that writes Bounds"                      => {"#{limits}def go\nrun { limits }\n1\nend", "go"},
    "PL42 limit: the same in a block inside a block"              => {"#{limits}def go\nrun { run { limits } }\n1\nend", "go"},
    "PL42 limit: a macro called by its type's path"               => {"class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend\ndef run(&)\nyield\nend\ndef go\nrun { Holder.limits }\n1\nend", "go"},
    "PL43 limit: the block of a method whose yield is macro text" => {"#{limits}#{text_yield}class Other\ndef limits(x)\nx\nend\nend\ndef go\nItems.new.each { limits(1) }\n1\nend", "go"},
  }.each do |place, (code, use)|
    it "#{place}: is refused by build once the block is typed, and not before" do
      case_outcomes(code).should eq(["compiles"] * 3)
      case_outcomes("#{code}\n#{use}").should eq(["compiles", "compiles", CASE_PLACEMENT])
    end
  end

  it "PL42 limit: reads an annotation name a macro builds where the macro expands" do
    code = "macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\ndef run(&)\nyield\nend\ndef go\nrun { tag NAME }\n1\nend\ngo"
    case_outcomes(code.sub("NAME", "Deprecated")).should eq(["compiles"] * 3)
    case_outcomes(code.sub("NAME", "Bounds")).should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  it "PL43: is checked early in the arguments and the receiver, which are outside the block" do
    case_outcomes("#{limits}def go\nrun(limits(1)) { 1 }\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("#{limits}#{text_yield}class Row\ndef limits(x)\nx\nend\nend\ndef with_row(x, &)\nwith Row.new yield\nend\ndef go\nwith_row(limits(1)) { 1 }\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("#{limits}def go\nlimits.run { 1 }\nend").should eq([CASE_PLACEMENT] * 3)
  end

  it "is checked early again after the block ends" do
    case_outcomes("#{limits}def go\nrun { 1 }\nlimits\n1\nend").should eq([CASE_PLACEMENT] * 3)
  end

  it "leaves an annotation written out in the block an error, called or not" do
    written = "begin\n@[Bounds(x: 1..2)]\ny = 1\nend"
    ["run { WRITTEN }", "run { run { WRITTEN } }", "run { run(WRITTEN) { 1 } }", "run { 1.limits(WRITTEN) }"].each do |body|
      case_outcomes("#{limits}def go\n#{body.sub("WRITTEN", written)}\n1\nend").should eq([CASE_PLACEMENT] * 3)
    end
  end

  it "takes what is written in a call that a macro may answer as the macro's data, until the call is typed" do
    written = "begin\n@[Bounds(x: 1..2)]\ny = 1\nend"
    dropped = "class Row\nmacro take(x)\n42\nend\nend\ndef run(&)\nwith Row.new yield\nend\ndef go\nrun { take(#{written}) }\nend"
    case_outcomes(dropped).should eq(["compiles"] * 3)
    case_outcomes("#{dropped}\ngo").should eq(["compiles"] * 3)
    kept = "macro take(x)\n42\nend\nclass Row\ndef take(x)\nx\nend\nend\ndef run(&)\nwith Row.new yield\nend\ndef go\nrun { take(#{written}) }\nend"
    case_outcomes(kept).should eq(["compiles"] * 3)
    case_outcomes("#{kept}\ngo").should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  it "PL43: gets the same answers in the standard library's each and map" do
    code = %(require "prelude"\n#{limits}class Other\ndef limits(x)\nx\nend\nend\n)
    ["[1].each { limits(1) }", "{1, 2}.map { limits(1) }"].each do |body|
      case_outcomes("#{code}def go\n#{body}\n1\nend").should eq(["compiles"] * 3)
      case_outcomes("#{code}def go\n#{body}\n1\nend\ngo").should eq(["compiles", "compiles", CASE_PLACEMENT])
    end
    case_outcomes("#{code}class Row\ndef mark(x)\nx\nend\nend\ndef go\n[1].each { @[Bounds(x: 1..2)]\ny = 1 }\nend").should eq([CASE_PLACEMENT] * 3)
  end
end

describe "an annotation at the end of a type's body" do
  {
    "module"                            => "module Mine\nannotation Foo\nend\nBODY\nend",
    "class"                             => "class Mine\nannotation Foo\nend\nBODY\nend",
    "generic class"                     => "class Mine(T)\nannotation Foo\nend\nBODY\nend",
    "class, above an empty macro"       => "class Mine\nannotation Foo\nend\nmacro nothing\nend\nBODY\nnothing\nend",
    "reopened class"                    => "class Mine\nannotation Foo\nend\nend\nclass Mine\nBODY\nend",
    "module inside the one that has it" => "module Mine\nannotation Foo\nend\nmodule Inner\nBODY\nend\nend",
  }.each do |place, code|
    it "PL39: names what the body can see (#{place})" do
      case_outcomes(code.sub("BODY", "@[Foo]")).should eq(["compiles"] * 3)
      case_outcomes(code.gsub("Foo", "Bounds").sub("BODY", "@[Bounds]")).should eq(["compiles"] * 3)
    end

    it "is refused there when it is the built-in Bounds, and by the main pass when it names nothing (#{place})" do
      case_outcomes(code.sub("BODY", "@[Bounds(x: 1..2)]")).should eq([CASE_PLACEMENT] * 3)
      case_outcomes(code.sub("BODY", "@[Nothing]"), "undefined constant Nothing").should eq(["compiles", "compiles", "undefined constant Nothing"])
    end
  end

  it "does not reach the declaration after the type" do
    program = top_level_semantic("annotation Foo\nend\nclass Mine\n@[Foo]\nend\nclass After\nend").program
    program.types["After"].annotations(program.types["Foo"].as(Crystal::AnnotationType)).should be_nil
  end
end

describe "a type parameter a generic parent or module passes on" do
  {
    "a class"                      => "class Crate(T)\nend\nclass Sub(U) < Crate(U)\nDEF\nend",
    "a module"                     => "module Shelf(T)\nend\nclass Sub(U)\ninclude Shelf(U)\nDEF\nend",
    "a class two levels up"        => "class Crate(T)\nend\nclass Middle(V) < Crate(V)\nend\nclass Sub(U) < Middle(U)\nDEF\nend",
    "a class given an Array of it" => "class Crate(T)\nend\nclass Sub(U) < Crate(Array(U))\nDEF\nend",
  }.each do |parent, code|
    {"T" => ":non_nil", "T?" => ":nilable", "T.class" => ":non_nil", "Array(T)" => "1..2", "Array(T.class)" => "1..2", "{T, Int32}" => ":non_nil"}.each do |type, rule|
      it "CT18: is not a concrete type: #{type}, from #{parent}" do
        message = "@[Bounds] needs a concrete type for 'x', not "
        case_outcomes(code.sub("DEF", "@[Bounds(x: #{rule})]\ndef a(x : #{type})\nend"), message).should eq([message] * 3)
      end
    end
  end

  {
    "a splat in a union, to a class"  => "class Crate(T)\nend\nclass Sub(*U) < Crate(Union(*U))\nDEF\nend",
    "a splat in a union, to a module" => "module Shelf(T)\nend\nclass Sub(*U)\ninclude Shelf(Union(*U))\nDEF\nend",
    "an array of a splat's union"     => "class Crate(T)\nend\nclass Sub(*U) < Crate(Array(Union(*U)))\nDEF\nend",
    "a splat, to a splat"             => "class Many(*T)\nend\nclass Sub(*U) < Many(*U)\nDEF\nend",
    "a metaclass"                     => "class Crate(T)\nend\nclass Sub(U) < Crate(U.class)\nDEF\nend",
    "a metaclass in a union"          => "class Crate(T)\nend\nclass Sub(U) < Crate(U.class | Nil)\nDEF\nend",
  }.each do |passed, code|
    it "CT18: is not a concrete type when the owner passes on #{passed}" do
      message = "@[Bounds] needs a concrete type for 'x', not T"
      case_outcomes(code.sub("DEF", "@[Bounds(x: :non_nil)]\ndef a(x : T)\nend"), message).should eq([message] * 3)
    end
  end

  it "is concrete when the parent is given a concrete metaclass, tuple or union" do
    {"Int32.class" => ":non_nil", "{Int32, String}" => ":non_nil", "Int32 | String" => ":non_nil", "Int32.class | Nil" => ":nilable"}.each do |type, rule|
      case_outcomes("class Crate(T)\nend\nclass Sub(U) < Crate(#{type})\n@[Bounds(x: #{rule})]\ndef a(x : T)\nend\nend").should eq(["compiles"] * 3)
    end
  end

  it "is concrete when the parent is given a concrete type" do
    case_outcomes("class Crate(T)\nend\nclass Sub < Crate(Int32)\n@[Bounds(x: 1..2)]\ndef a(x : T)\nend\nend").should eq(["compiles"] * 3)
    case_outcomes("class Crate(T)\nend\nclass Sub(U) < Crate(Int32)\n@[Bounds(x: 1..2)]\ndef a(x : T)\nend\nend").should eq(["compiles"] * 3)
  end

  it "leaves a type of that name in the class's own body alone" do
    case_outcomes("class Crate(T)\nend\nclass Sub(U) < Crate(U)\nclass T\nend\n@[Bounds(x: :non_nil)]\ndef a(x : T)\nend\nend").should eq(["compiles"] * 3)
  end
end

describe "documented limits of @[Bounds]" do
  it "PL40 limit: treats the arguments of another annotation as data" do
    case_outcomes("annotation Foo\nend\n@[Foo(begin; @[Bounds(x: 1..2)]; 1; end)]\ndef read\nend").should eq(["compiles"] * 3)
  end

  it "CT19 limit: takes an optional number by its width, because the language keeps Int out of unions" do
    message = "can't use Int in unions yet, use a more specific type"
    case_outcomes("@[Bounds(x: 1..2)]\ndef read(x : Int?)\nend", message).should eq([message] * 3)
    case_outcomes("@[Bounds(x: 1..2)]\ndef read(x : Int32?)\nend").should eq(["compiles"] * 3)
  end
end

describe "case book: placement" do
  {
    "PL01: an unread top-level constant's value"         => "LIMIT = begin\n@[Bounds(x: 1..2)]\ny = 1\ny\nend",
    "PL02: a top-level constant's value that is read"    => "LIMIT = begin\n@[Bounds(x: 1..2)]\ny = 1\ny\nend\nLIMIT",
    "PL03: a class constant's value a method reads"      => "class Holder\nSIZE = begin\n@[Bounds(x: 1..2)]\n1\nend\ndef size\nSIZE\nend\nend\nHolder.new.size",
    "PL04: a declared-type constant's value"             => "LIMIT : Int32 = begin\n@[Bounds(x: 1..2)]\n1\nend\nLIMIT",
    "PL05: a proc literal held in a constant"            => "F = ->(x : Int32) do\n@[Bounds(x: 1..2)]\ny = x\ny\nend\nF",
    "PL06: @[:: Bounds( in {% begin %} text"             => "def read\n{% begin %}\n@[:: Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "PL07: @[:: and a line break in {% if false %} text" => "def read\n{% if false %}\n@[::\n  Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "PL09: a continued line in macro text"               => "def read\n{% begin %}\n@[ \\\n Bounds (x: 1..2)]\ny = 1\n{% end %}\nend",
    "PL10: a tab and CRLF after :: in {% for %} text"    => "def read\n{% for i in [1] %}\n@[::\t\r\n Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "PL26: a body a later definition replaces"           => "def read\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\n2\nend\nread",
    "PL27: {% if true %} text in a called body"          => "def read : Int32\n{% if true %}\n@[Bounds(x: 1..2)]\n1\n{% end %}\nend\nread",
    "PL28: @[::Bounds] written in a body"                => "def read\n@[::Bounds(x: 1..2)]\n1\nend",
    "PL29: a fun body"                                   => "fun read : Int32\n@[Bounds(x: 1..2)]\n1\nend",
    # The lexer reads the comment as a comment and the parser reads the
    # annotation across it (#495).
    "PL08: @[:: then a comment, then Bounds on the next line, in macro text" => "def read\n{% begin %}\n@[:: # limits\nBounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    "PL14: a macro block inside a comment that splits @[:: from Bounds("     => "def read\n{% begin %}\n@[:: # test {% if false %}ok{% end %}\nBounds(x: 1..2)]\ny = 1\n{% end %}\nend",
    # The text of a macro the body calls by name is the body's text (#496).
    "PL16: a macro call in a called body that writes @[Bounds]"    => "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\nend\nread",
    "PL32: a macro call in an uncalled body that writes @[Bounds]" => "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\n1\nend",
    # The name is looked up as any type name is, so an alias names Bounds
    # too (#491).
    "PL21: an alias of Bounds above a top-level local" => "alias MyBounds = Bounds\n@[MyBounds(x: 1..2)]\ny = 1\ny",
    "PL22: an alias of Bounds at the end of the file"  => "alias MyBounds = Bounds\n@[MyBounds(x: 1..2)]",
    "PL23: an alias of Bounds inside a method body"    => "alias MyBounds = Bounds\ndef read\n@[MyBounds(x: 1..2)]\ny = 1\ny\nend\nread",
    # A constant's value is read like a body, macro text included (#490,
    # #488).
    "PL24: Bounds in {% begin %} inside an unread constant's value"           => "LIMIT = begin\n{% begin %}\n@[Bounds(x: 1..2)]\ny = 1\ny\n{% end %}\nend",
    "PL25: Bounds in {% if true %} inside a constant's value that is read"    => "LIMIT = begin\n{% if true %}\n@[Bounds(x: 1..2)]\ny = 1\ny\n{% end %}\nend\nLIMIT",
    "H02: Bounds in macro text before a {{ }} expression in an uncalled body" => "def read\n{% begin %}\n@[Bounds(x: 1..2)]\ny = {{ 1 }}\n{% end %}\nend",
    "H02: Bounds in macro text before a nested {% if %} in an uncalled body"  => "def read\n{% begin %}\n@[Bounds(x: 1..2)]\n{% if true %}\ny = 1\n{% end %}\n{% end %}\nend",
  }.each do |place, code|
    it "#{place}: refused in build and docs" do
      case_outcomes(code).should eq([CASE_PLACEMENT] * 3)
    end
  end

  {
    "PL11: a comment ending in @[ above a line starting Bounds(" => "def read\n{% if false %}\n# see @[\nBounds(1)\n{% end %}\n1\nend\nread",
    "PL12: a namespaced Bounds(T) under a comment ending in @["  => "module Geo\nstruct Bounds(T)\nend\ndef self.make\n{% begin %}\n# corners, written as @[\nBounds(Int32).new\n{% end %}\nend\nend\nGeo.make",
    "PL13: prose naming Bounds( in a comment after @[::"         => "def read\n{% begin %}\n@[:: # use Bounds(x: 1..2) on the method\nDeprecated]\ny = 1\n{% end %}\nend\nread",
    "PL20: a user's own @[Mine::Bounds] in a body"               => "module Mine\nannotation Bounds\nend\ndef self.read\n@[Mine::Bounds]\nx = 1\nx\nend\nend\nMine.read",
    "PL30: Deprecated in a constant's value"                     => "LIMIT = begin\n@[Deprecated]\ny = 1\ny\nend\nLIMIT",
    "PL31: a bounded initialize with an ivar parameter"          => "class Crate\n@[Bounds(port: 1..2)]\ndef initialize(@port : Int32)\nend\nend\nCrate.new(1)",
    # Text inside a string literal or a comment is text (#482).
    "PL15: a string literal containing @[Bounds( in macro text"     => %(def read\n{% begin %}\n"@[Bounds(x: 1..2)]"\n{% end %}\nend\nread),
    "PL15: a percent literal and a heredoc containing @[Bounds("    => "def read\n{% begin %}\na = %(@[Bounds(x: 1..2)])\nb = <<-TEXT\n  @[Bounds(x: 1..2)]\n  TEXT\n{% end %}\nend\nread",
    "H01: a comment holding a whole @[::Bounds(...)] in macro text" => "def read\n{% begin %}\n# @[\t::Bounds(x: 1..2)]\ny = 1\n{% end %}\n1\nend\nread",
    # A bare name is looked up from where it is written, so inside Mine it
    # is Mine's own annotation.
    "PL19: a user's own Bounds used bare in a body of its namespace" => "module Mine\nannotation Bounds\nend\ndef self.read\n@[Bounds]\nx = 1\nx\nend\nend\nMine.read",
    "PL19: a user's own Bounds used bare in macro text"              => "module Mine\nannotation Bounds\nend\ndef self.read\n{% begin %}\n@[Bounds]\nx = 1\nx\n{% end %}\nend\nend\nMine.read",
    # The text of a macro the body calls is read from the body's scope too.
    "PL19: a called macro that writes a user's own Bounds by its path" => "module Mine\nannotation Bounds\nend\nend\nmacro mark\n@[Mine::Bounds]\nx = 1\nend\ndef read\nmark\n1\nend\nread",
    "PL19: a called macro that writes a user's own Bounds bare"        => "module Mine\nannotation Bounds\nend\nmacro mark\n@[Bounds]\nx = 1\nend\ndef self.read\nmark\n1\nend\nend\nMine.read",
  }.each do |place, code|
    it "#{place}: compiles" do
      case_outcomes(code).should eq(["compiles"] * 3)
    end
  end

  it "PL19: a namespace's own Bounds does not hide ::Bounds written with its global path" do
    case_outcomes("module Mine\nannotation Bounds\nend\ndef self.read\n@[::Bounds(x: 1..2)]\nx = 1\nx\nend\nend").should eq([CASE_PLACEMENT] * 3)
  end

  it "PL16, PL32: the refusal names the macro, where its text writes @[Bounds], and the call" do
    error = expect_raises(Crystal::TypeException) { top_level_semantic("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\n1\nend") }
    error.message.to_s.should contain("#{CASE_PLACEMENT}. Macro 'limits' writes @[Bounds] at ")
    error.message.to_s.should contain(":2:1, and this call puts it inside a method, fun, constant or typeof")
    error.line_number.should eq(6)
  end

  it "PL16: a macro of a type, called by its path or from inside the type, is found as the compiler finds it" do
    case_outcomes("class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\nend\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend\ndef read\nHolder.limits\nend").should eq([CASE_PLACEMENT] * 3)
  end

  it "PL16: a macro that writes a bounded method is legal where it is called outside a body, and a same-named method call is left alone" do
    case_outcomes("macro reader(name)\n@[Bounds(x: 1..2)]\ndef {{name.id}}(x : Int32)\nend\nend\nreader read").should eq(["compiles"] * 3)
    case_outcomes("macro limits\n@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend\nend\nclass Holder\ndef self.limits\n1\nend\nend\ndef use\nHolder.limits\nend\nuse").should eq(["compiles"] * 3)
  end

  # PL17 (#496) is the documented limit of the placement check: Crystal runs
  # a macro expression only where it types the body that holds it. What the
  # expression computes is checked there (by build, for a body
  # the program calls); `crystal docs` types no body, and no pass types a
  # body nothing calls.
  # A typeof's expressions are typed where the type is used, never by the
  # top-level pass, so that pass hands every typeof it passes by to the walk
  # that reads method bodies: build and docs answer alike.
  {
    "a typeof in a top-level expression"         => "x = TYPEOF",
    "a typeof at class level"                    => "class Holder\nx = TYPEOF\nend",
    "a typeof in a generic's arguments"          => "class Crate(T)\nend\nx = Crate(TYPEOF).new",
    "a typeof under sizeof"                      => "x = sizeof(TYPEOF)",
    "an uninitialized variable's typeof"         => "x = uninitialized TYPEOF",
    "a local variable's declared typeof"         => "x : TYPEOF = 1",
    "a proc literal's parameter typeof"          => "f = ->(x : TYPEOF) { x }",
    "a proc literal's return typeof"             => "f = ->(x : Int32) : TYPEOF { x }",
    "a proc pointer's argument typeof"           => "def take(x : Int32)\nx\nend\nf = ->take(TYPEOF)",
    "a typeof in a block at the top level"       => "def run(&)\nyield\nend\nrun do\nx = TYPEOF\nend",
    "a typeof a top-level macro call expands to" => "macro make\nx = TYPEOF\nend\nmake",
  }.each do |place, code|
    it "refuses Bounds written inside #{place} in build and docs" do
      case_outcomes(code.gsub("TYPEOF", "typeof(begin\n@[Bounds(x: 1..2)]\ny = 1\n1\nend)")).should eq([CASE_PLACEMENT] * 3)
    end
  end

  it "reads a typeof at the top level as it reads a body: another annotation and a string compile" do
    case_outcomes("x = typeof(begin\n@[Deprecated]\ny = 1\n1\nend)").should eq(["compiles"] * 3)
    case_outcomes(%(x = typeof(begin\ny = "@[Bounds(x: 1..2)]"\n1\nend))).should eq(["compiles"] * 3)
    case_outcomes("x = typeof(1)\nclass Crate(T)\nend\ny = Crate(typeof(1)).new").should eq(["compiles"] * 3)
    case_outcomes("x = typeof(begin\n@[NoSuchAnnotation]\ny = 1\n1\nend)", "undefined constant NoSuchAnnotation").should eq(["compiles", "compiles", "undefined constant NoSuchAnnotation"])
    case_outcomes("x = typeof(begin\n{% begin %}\n@[Bounds(x: 1..2)]\ny = 1\n{% end %}\n1\nend)").should eq([CASE_PLACEMENT] * 3)
  end

  it "leaves a macro's arguments and parameter defaults alone until the macro pastes them: they are data, not code" do
    case_outcomes("macro ignore(x)\nend\nignore(begin\n@[Bounds(x: 1..2)]\n1\nend)").should eq(["compiles"] * 3)
    case_outcomes("macro make(x = begin\n@[Bounds(x: 1..2)]\n1\nend)\nend\nmake").should eq(["compiles"] * 3)
    case_outcomes("macro paste(x)\n{{ x }}\nend\npaste(begin\n@[Bounds(x: 1..2)]\ny = 1\nend)").should eq([CASE_PLACEMENT] * 3)
  end

  it "PL16, PL32: a macro inherited from a parent class or an included module is found as the compiler finds it" do
    {"class Base" => "class Child < Base", "module Base" => "class Child\ninclude Base"}.each do |owner, child|
      holder = "#{owner}\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend\n#{child}\ndef read\nlimits\n1\nend\nend"
      case_outcomes(holder).should eq([CASE_PLACEMENT] * 3)
      case_outcomes("#{holder}\nChild.new.read").should eq([CASE_PLACEMENT] * 3)
    end
  end

  it "PL35: leaves discarded arguments and unused macro defaults alone in called and uncalled methods" do
    argument = "begin\n@[Bounds(x: 3..4)]\n9\nend"
    discard = "macro discard_it(x = #{argument})\n42\nend"
    {"", "\npreview"}.each do |call|
      case_outcomes("#{discard}\ndef preview\ndiscard_it\nend#{call}").should eq(["compiles"] * 3)
      case_outcomes("#{discard}\ndef preview\ndiscard_it(#{argument})\nend#{call}").should eq(["compiles"] * 3)
      case_outcomes("#{discard}\ndef preview\ndiscard_it(x: #{argument})\nend#{call}").should eq(["compiles"] * 3)
    end
  end

  it "PL35: checks ordinary arguments as written and pasted arguments only where the macro expands" do
    argument = "begin\n@[Bounds(x: 3..4)]\ny = 9\nend"
    body = "def preview\nuse_it(#{argument})\nend"
    case_outcomes("def use_it(x)\nx\nend\n#{body}").should eq([CASE_PLACEMENT] * 3)
    paste = "macro use_it(x)\n{{ x }}\nend\n#{body}"
    case_outcomes("#{paste}\npreview").should eq(["compiles", "compiles", CASE_PLACEMENT])
    case_outcomes(paste).should eq(["compiles"] * 3)
  end

  it "has no typeof to read where the grammar takes only a type's name: a rescued type" do
    expect_raises(Crystal::SyntaxException, "expecting any of these tokens: CONST, ::") { parse("begin\n1\nrescue ex : typeof(1)\n2\nend") }
  end

  it "PL17: a {{ }} expression inside a top-level typeof writes @[Bounds] only where the main pass types it: the same limit" do
    case_outcomes(%(x = typeof(begin\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\n1\nend))).should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  it "PL17: a {{ }} expression in a called body that writes @[Bounds]: refused by build, a documented limit for docs" do
    case_outcomes(%(def read\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\nend\nread)).should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  it "PL17: the same expression in a body nothing calls is never run, a documented limit" do
    case_outcomes(%(def read\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\nend)).should eq(["compiles"] * 3)
  end

  it "PL17: a {{ }} expression in a constant's value that writes @[Bounds] is refused by build once the constant is read: the same limit" do
    code = %(LIMIT = begin\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\n1\nend)
    case_outcomes(code).should eq(["compiles"] * 3)
    case_outcomes("#{code}\nLIMIT").should eq(["compiles", "compiles", CASE_PLACEMENT])
    case_outcomes(%(class Holder\nSIZE = begin\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\n1\nend\ndef size\nSIZE\nend\nend\nHolder.new.size)).should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  it "PL17: an alias of Bounds or an unknown annotation a {{ }} expression writes is refused where the body is typed" do
    case_outcomes(%(def read\n{{ "@[NoSuchAnnotation]\\ny = 1".id }}\nend\nread), "undefined constant NoSuchAnnotation").should eq(["compiles", "compiles", "undefined constant NoSuchAnnotation"])
    case_outcomes(%(alias MyBounds = Bounds\ndef read\n{{ "@[MyBounds(x: 1..2)]\\ny = 1".id }}\nend\nread)).last.should eq(CASE_PLACEMENT)
  end

  it "PL17: a macro call written inside macro text, and a macro another macro calls, write @[Bounds] only once expanded: the same limit" do
    call_in_text = "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\n{% begin %}\nlimits\n{% end %}\n1\nend"
    case_outcomes(call_in_text).should eq(["compiles"] * 3)
    case_outcomes(call_in_text + "\nread").should eq(["compiles", "compiles", CASE_PLACEMENT])
    call_in_a_macro = "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nmacro outer\nlimits\nend\ndef read\nouter\n1\nend"
    case_outcomes(call_in_a_macro).should eq(["compiles"] * 3)
    case_outcomes(call_in_a_macro + "\nread").should eq(["compiles", "compiles", CASE_PLACEMENT])
  end

  # PL18 (#496): a name a macro expression builds exists only once the text
  # expands, so the main pass checks it there.
  {
    "PL18 limit: an annotation name built by {{ }} in {% begin %} text of a body" => {"read", %(def read\n{% begin %}\n@[{{ "Bounds".id }}(x: 1..2)]\ny = 1\n{% end %}\n1\nend)},
    "PL18 limit: an annotation name a nested {% if %} writes"                     => {"read", "def read\n{% begin %}\n@[{% if true %}Bounds{% end %}(x: 1..2)]\ny = 1\n{% end %}\n1\nend"},
    "PL18 limit: an annotation name built by {{ }} in a constant's value"         => {"LIMIT", %(LIMIT = begin\n{% begin %}\n@[{{ "Bounds".id }}(x: 1..2)]\ny = 1\ny\n{% end %}\nend)},
    "PL18 limit: a name built by a macro the body calls"                          => {"read", %(macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\ndef read\ntag Bounds\n1\nend)},
    "PL18 limit: a name built by a macro of a type"                               => {"LIMIT", %(class Holder\nmacro tag(name)\n@[{{ name.id }}]\ny = 1\nend\nend\nLIMIT = begin\nHolder.tag Bounds\n1\nend)},
  }.each do |place, (use, code)|
    it "#{place}: is refused by build once the text expands, and not before" do
      case_outcomes(code).should eq(["compiles"] * 3)
      case_outcomes("#{code}\n#{use}").should eq(["compiles", "compiles", CASE_PLACEMENT])
    end

    it "#{place}: leaves another annotation's name alone" do
      case_outcomes("#{code.sub("(x: 1..2)", "").sub("tag Bounds", "tag Deprecated").sub(%("Bounds"), %("Deprecated")).sub("}Bounds{", "}Deprecated{")}\n#{use}").should eq(["compiles"] * 3)
    end
  end

  it "PL18: the same macro called outside a body, a same-named method call and a called macro with its name written out all compile" do
    case_outcomes(%(macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\ntag Deprecated\ndef read\n1\nend\nread)).should eq(["compiles"] * 3)
    case_outcomes(%(macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\nclass Holder\ndef self.tag(name)\n1\nend\nend\ndef read\nHolder.tag(1)\nend\nread)).should eq(["compiles"] * 3)
    case_outcomes(%(macro tag\n@[Deprecated]\ny = 1\nend\ndef read\ntag\n1\nend\nread)).should eq(["compiles"] * 3)
  end

  it "PL18: a computed annotation name stays legal in macro text outside a body, and in a comment inside one" do
    case_outcomes(%(macro make(name)\n@[{{ name.id }}]\ndef read\nend\nend\nmake Deprecated)).should eq(["compiles"] * 3)
    case_outcomes(%(def read\n{% begin %}\n# @[{{ "Bounds".id }}(x: 1..2)]\ny = 1\n{% end %}\n1\nend\nread)).should eq(["compiles"] * 3)
  end

  # A documented limit of reading macro text as written: `/.../` and a
  # command in backticks there are code to the macro lexer.
  it "limit: @[Bounds] inside a /regex/ or a command in macro text is read as an annotation; %r(...) is read as a literal" do
    case_outcomes("def read\n{% begin %}\n/@[Bounds]/\n{% end %}\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("macro match\n/@[Bounds]/\nend\ndef read\nmatch\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("def read\n{% begin %}\n`@[Bounds]`\n{% end %}\nend").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("def read\n{% begin %}\n`@[Other]`\n{% end %}\nend").should eq(["compiles"] * 3)
    case_outcomes("def read\n{% begin %}\n%r(@[Bounds])\n{% end %}\nend").should eq(["compiles"] * 3)
  end

  it "OTH08 (#475): keeps the compiler's own answer for an unknown annotation: refused where the code is typed" do
    message = "undefined constant NoSuchAnnotation"
    {
      "@[NoSuchAnnotation]\ny = 1\ny",
      "def read\n@[NoSuchAnnotation]\ny = 1\ny\nend\nread",
      "def read\n{% begin %}\n@[NoSuchAnnotation]\ny = 1\n{% end %}\n1\nend\nread",
      "LIMIT = begin\n@[NoSuchAnnotation]\n1\nend\nLIMIT",
      "def read\nend\n@[NoSuchAnnotation]",
    }.each do |code|
      case_outcomes(code, message).should eq(["compiles", "compiles", message])
    end
    case_outcomes("def read\n@[NoSuchAnnotation]\ny = 1\ny\nend").should eq(["compiles"] * 3)
    case_outcomes("@[NoSuchAnnotation]\nclass Sample\nend", message).should eq([message] * 3)
  end
end

# `MainVisitor#visit(node : Annotation)` holds two checks that came from two
# branches. Written as two methods, the later one would replace the earlier
# without a word, so this example needs both.
describe Crystal::MainVisitor do
  describe "#visit" do
    it "refuses an unknown annotation on a local, and a Bounds only the expansion of a called body writes" do
      expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") { semantic("@[NoSuchAnnotation]\ny = 1") }
      case_outcome { semantic(%(def read\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\nend\nread)) }.should contain(CASE_PLACEMENT)
    end
  end
end

# In the passes every annotation goes through, this change acts on
# `@[Bounds]` alone. Each program reads the annotation back.
describe "an annotation that is not Bounds" do
  read_back = "def read\n{% if @type.instance_vars.first.annotation(Mark) %}\n1\n{% else %}\n\"none\"\n{% end %}\nend\n"

  {
    "declared after the instance variable"         => "class Row\n@[Mark]\n@x : Int32 = 1\n#{read_back}end\nannotation Mark\nend\n",
    "declared before the instance variable"        => "annotation Mark\nend\nclass Row\n@[Mark]\n@x : Int32 = 1\n#{read_back}end\n",
    "above a method whose body assigns it first"   => "annotation Mark\nend\nclass Row\n@[Mark]\ndef initialize\n@x = 1\nend\n#{read_back}end\n",
    "above a bounded method whose body assigns it" => "annotation Mark\nend\nclass Row\n@[Mark]\n@[Bounds(y: 1..2)]\ndef initialize(y : Int32 = 1)\n@x = 1\nend\n#{read_back}end\n",
  }.each do |place, code|
    it "PL47: reaches the instance variable as it always has (#{place})" do
      assert_type("#{code}Row.new.read") { int32 }
    end
  end

  it "PL47: Bounds stays on its method and never reaches the variable its body assigns" do
    code = "class Row\n@[Bounds(y: 1..2)]\ndef initialize(y : Int32 = 1)\n@x = 1\nend\n#{read_back.sub("Mark", "Bounds")}end\n"
    assert_type("#{code}Row.new.read") { string }
  end

  it "PL47: may be declared below the statement or the enum member it is written on" do
    ["enum Color\n@[Later]\nRed\nend", "@[Later]\nlimit = 1", "def read\n@[Later]\ny = 1\ny\nend\nread"].each do |code|
      case_outcomes("#{code}\nannotation Later\nend").should eq(["compiles"] * 3)
    end
  end
end

describe "a typeof in a top-level block" do
  it "PL48: leaves a macro call there to the main pass, which knows the object the block runs with" do
    code = "class Row\ndef mark(x)\nx\nend\nend\nmacro mark(x)\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef run(&)\nwith Row.new yield\nend\n"
    case_outcomes("#{code}run { typeof(mark(1)) }").should eq(["compiles"] * 3)
    case_outcomes("#{code}run { x = uninitialized typeof(mark(1)); 1 }").should eq(["compiles"] * 3)
    case_outcomes("#{code}typeof(mark(1))").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("#{code}run { 1 }\ntypeof(mark(1))").should eq([CASE_PLACEMENT] * 3)
    case_outcomes("#{code}run { typeof(begin; @[Bounds(x: 1..2)]; 1; end) }").should eq([CASE_PLACEMENT] * 3)
  end
end

describe "case book: concrete-type check" do
  {
    "CT01" => {"x : typeof(1).class)", "x"},
    "CT02" => {"x : typeof(1) -> Int32)", "x"},
    "CT03" => {"x : Int32 -> typeof(1))", "x"},
    "CT04" => {"x : Proc(typeof(1), Int32))", "x"},
    "CT05" => {"x : NamedTuple(a: typeof(1)))", "x"},
    "CT06" => {"x : T.class) forall T", "x"},
    "CT07" => {"x : T -> Int32) forall T", "x"},
    "CT08" => {"x : {a: T}) forall T", "x"},
    "CT09" => {"x : typeof(1) | Nil)", "x"},
    "CT10" => {"x : Array(typeof(1)))", "x"},
    "CT15" => {"x : T) forall T", "x"},
  }.each do |id, (signature, key)|
    it "#{id}: refuses #{signature.rchop(')')} in build" do
      code = "@[Bounds(#{key}: :non_nil)]\ndef take(#{signature}\nend"
      expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for '#{key}', not ") { bound_in(code, key) }
      expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for '#{key}', not ") { semantic(code) }
    end
  end

  it "CT11: refuses a returns: type Int32 -> typeof(1) in build" do
    code = "@[Bounds(returns: :non_nil)]\ndef make : Int32 -> typeof(1)\nend"
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'returns', not ") { bound_in(code, "returns") }
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'returns', not ") { semantic(code) }
  end

  it "CT12: accepts a concrete generic class whose name matches a forall variable" do
    code = "class T(A)\nend\n@[Bounds(x: :non_nil)]\ndef take(a : T, x : T(Int32)) forall T\nend\ntake(1, T(Int32).new)\ntake(true, T(Int32).new)"
    bound_in(code).marker?.should be_true
    assert_no_errors code
  end

  it "CT16: refuses a type parameter of the enclosing generic class in build" do
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'item', not T") do
      semantic("class Holder(T)\n@[Bounds(item: :non_nil)]\ndef put(item : T)\nend\nend\nHolder(Int32).new.put(1)")
    end
  end

  it "CT13 (#497): a path under a forall variable (T::Nested): refused with the concrete-type message" do
    code = "@[Bounds(x: :non_nil)]\ndef take(x : T::Nested) forall T\nend"
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'x', not T::Nested") { bound_in(code) }
    expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'x', not T::Nested") { semantic(code) }
  end

  it "CT13: a path under a type parameter of the enclosing generic class is refused the same way" do
    case_outcomes("class Box(T)\n@[Bounds(x: :non_nil)]\ndef take(x : T::Nested) : Nil\nend\nend", "@[Bounds] needs a concrete type for 'x', not T::Nested").should eq(["@[Bounds] needs a concrete type for 'x', not T::Nested"] * 3)
  end

  it "CT14 (#493): an enclosing generic type parameter under .class: refused in build and docs" do
    case_outcomes("class Box(T)\n@[Bounds(x: :non_nil)]\ndef take(x : T.class) : Nil\nend\nend", "@[Bounds] needs a concrete type for 'x', not T.class").should eq(["@[Bounds] needs a concrete type for 'x', not T.class"] * 3)
  end

  {
    "a union member"               => "T | Nil",
    "a generic argument"           => "Array(T)",
    "a generic's metaclass (#493)" => "Array(T).class",
    "a union's metaclass (#493)"   => "(T | Nil).class",
    "a proc parameter"             => "T -> Int32",
    "a named tuple entry"          => "{a: T}",
    "self in the generic"          => "self",
    "a returns: type"              => nil,
  }.each do |place, restriction|
    it "CT14: an enclosing generic type parameter as #{place} is refused in build and docs" do
      code = if restriction
               "class Box(T)\n@[Bounds(x: :non_nil)]\ndef take(x : #{restriction}) : Nil\nend\nend"
             else
               "class Box(T)\n@[Bounds(returns: :non_nil)]\ndef take : T\nend\nend"
             end
      message = "@[Bounds] needs a concrete type for '#{restriction ? "x" : "returns"}', not "
      case_outcomes(code, message).should eq([message] * 3)
    end
  end

  it "CT12, CT14: a name that only looks like a type variable is a concrete type" do
    case_outcomes("class T\nend\n@[Bounds(x: :non_nil)]\ndef take(a : T, x : ::T) forall T\nend").should eq(["compiles"] * 3)
    case_outcomes("class Other\nend\nclass Box(T)\n@[Bounds(x: :non_nil)]\ndef take(x : Other) : Nil\nend\nend").should eq(["compiles"] * 3)
    case_outcomes("class Plain\n@[Bounds(x: :non_nil)]\ndef take(x : self) : Nil\nend\nend").should eq(["compiles"] * 3)
  end
end

describe Crystal::BoundsAnnotation do
  describe ".waits_for_a_call?" do
    it "is true for a restriction that names a forall variable" do
      restriction_waits_for_a_call?("x : T) forall T").should be_true
    end

    context "at the boundary" do
      it "reads the first name of a path, at any depth of the restriction" do
        restriction_waits_for_a_call?("x : T::Nested) forall T").should be_true
        restriction_waits_for_a_call?("x : Array(T)) forall T").should be_true
        restriction_waits_for_a_call?("x : T.class)", "Box(T)").should be_true
        restriction_waits_for_a_call?("x : self)", "Box(T)").should be_true
        restriction_waits_for_a_call?("x : typeof(1))").should be_true
      end

      it "is false for a concrete name beside a variable: a generic's own name, a global path, self outside a generic" do
        restriction_waits_for_a_call?("x : T(Int32)) forall T").should be_false
        restriction_waits_for_a_call?("x : ::T) forall T").should be_false
        restriction_waits_for_a_call?("x : Other::T) forall T").should be_false
        restriction_waits_for_a_call?("x : self)", "Plain").should be_false
        restriction_waits_for_a_call?("x : Int32)", "Box(T)").should be_false
      end
    end

    context "just past the boundary" do
      it "makes a bound on such a restriction an error that names it" do
        expect_raises(Crystal::TypeException, "@[Bounds] needs a concrete type for 'x', not T::Nested") do
          bound_in("@[Bounds(x: :non_nil)]\ndef take(x : T::Nested) forall T\nend")
        end
      end
    end
  end
end

# Whether the restriction of the first parameter of `def take(` + *signature*
# waits for a call, read in *owner* (a class to declare) or at the top level.
private def restriction_waits_for_a_call?(signature : String, owner : String? = nil) : Bool
  code = "def take(#{signature}\nend"
  code = "class #{owner}\n#{code}\nend" if owner
  program = top_level_semantic(code).program
  scope = owner ? program.types[owner.split('(').first] : program
  method = scope.lookup_defs("take").first
  restriction = method.args.first.restriction || raise "the first parameter of take needs a restriction"
  Crystal::BoundsAnnotation.waits_for_a_call?(restriction, method, scope)
end

describe "case book: float limit" do
  {
    "FL01" => {"1e9223372036854775807", "Float64", "limit 1e9223372036854775807 for 'x : Float64' overflows at Float64 precision"},
    "FL02" => {"1.0e-9223372036854775808", "Float64", "limit 1.0e-9223372036854775808 for 'x : Float64' underflows to 0.0 at Float64 precision"},
    "FL03" => {"1e2147483647", "Float32", "limit 1e2147483647 for 'x : Float32' overflows at Float32 precision"},
    "FL04" => {"1e-2147483650", "Float32", "limit 1e-2147483650 for 'x : Float32' underflows to 0.0 at Float32 precision"},
    "FL05" => {"10e9223372036854775807", "Float64", "limit 10e9223372036854775807 for 'x : Float64' overflows at Float64 precision"},
    "FL06" => {"0.1e-9223372036854775808", "Float32", "limit 0.1e-9223372036854775808 for 'x : Float32' underflows to 0.0 at Float32 precision"},
    "FL07" => {"1e9223372036854775808", "Float64", "limit 1e9223372036854775808 for 'x : Float64' overflows at Float64 precision"},
    "FL21" => {"0.#{"0" * 49}1", "Float32", "underflows to 0.0 at Float32 precision"},
    "FL22" => {"0.1", "Float64", "limit 0.1 for 'x : Float64' rounds at Float64 precision; the nearest Float64 value to write is 0.1000000000000000055511151231257827021181583404541015625"},
  }.each do |id, (literal, type, message)|
    it "#{id}: refuses the literal #{literal[0, 24]} on #{type} by name" do
      code = "@[Bounds(x: 0.0..#{literal})]\ndef ratio(x : #{type})\nend"
      expect_raises(Crystal::TypeException, message) { bound_in(code) }
      expect_raises(Crystal::TypeException, message) { semantic(code) }
    end
  end

  {
    "FL08" => {"BIG = 1e9223372036854775807", "Float64", "limit BIG for 'x : Float64' holds 1e9223372036854775807, which overflows at Float64 precision"},
    "FL09" => {"TINY = 1.0e-9223372036854775808", "Float64", "limit TINY for 'x : Float64' holds 1.0e-9223372036854775808, which underflows to 0.0 at Float64 precision"},
    "FL10" => {"TINY : Float32 = 1e-50", "Float32", "limit TINY for 'x : Float32' holds 1e-50, which underflows to 0.0 at Float32 precision"},
    "FL11" => {"TINY : Float32? = 1.0e-50", "Float32", "limit TINY for 'x : Float32' holds 1.0e-50, which underflows to 0.0 at Float32 precision"},
    "FL12" => {"HUGE = 1.0e100_f32", "Float64", "limit HUGE for 'x : Float64' holds 1.0e100_f32, which overflows at Float32 precision"},
    "FL13" => {"TINY = 1.0e-50_f32", "Float32", "limit TINY for 'x : Float32' holds 1.0e-50_f32, which underflows to 0.0 at Float32 precision"},
    "FL14" => {"TINY = 1.0e-400", "Float64", "limit TINY for 'x : Float64' holds 1.0e-400, which underflows to 0.0 at Float64 precision"},
    "FL15" => {"HUGE = 1.0e400", "Float64", "limit HUGE for 'x : Float64' holds 1.0e400, which overflows at Float64 precision"},
    "FL16" => {"LIMIT = 1.0000000596046448", "Float32", "limit LIMIT = 1.0000000596046448 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 1.0"},
  }.each do |id, (declaration, type, message)|
    it "#{id}: refuses #{declaration.inspect} on #{type} by name" do
      name = declaration.split(/[ :=]/).first
      code = "#{declaration}\n@[Bounds(x: 0.0..#{name})]\ndef ratio(x : #{type})\nend"
      expect_raises(Crystal::TypeException, message) { bound_in(code) }
      expect_raises(Crystal::TypeException, message) { semantic(code) }
    end
  end

  it "FL23: accepts zero written with an extreme exponent" do
    bound_in("@[Bounds(x: 0e9223372036854775807..1.0)]\ndef ratio(x : Float64)\nend").minimum.should eq(0.0)
  end

  it "FL17 (#492): a declared Float32 constant beyond Float64 is refused at Float32 precision" do
    expect_raises(Crystal::TypeException, "limit HUGE for 'x : Float32' holds 1.0e400, which overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38") do
      bound_in("HUGE : Float32 = 1.0e400\n@[Bounds(x: 0.0..HUGE)]\ndef ratio(x : Float32)\nend")
    end
  end

  it "FL18 (#492): a negative declared Float32 constant beyond Float64 is refused at Float32 precision" do
    expect_raises(Crystal::TypeException, "limit NEG_HUGE for 'x : Float32' holds -1.0e400, which overflows at Float32 precision; the nearest Float32 value to write is -3.4028234663852885981170418348451692544e38") do
      bound_in("NEG_HUGE : Float32 = -1.0e400\n@[Bounds(x: NEG_HUGE..0.0)]\ndef ratio(x : Float32)\nend")
    end
  end

  it "FL19 (#492): a declared Float32 constant below Float64 is refused at Float32 precision" do
    expect_raises(Crystal::TypeException, "limit TINY for 'x : Float32' holds 1.0e-400, which underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0") do
      bound_in("TINY : Float32 = 1.0e-400\n@[Bounds(x: 0.0..TINY)]\ndef ratio(x : Float32)\nend")
    end
  end

  it "FL20 (#494): a derived limit names what it is written as and the operand at fault" do
    expect_raises(Crystal::TypeException, "limit HALF for 'x : Float64' is BIG / 2, and BIG holds 1e400, which overflows at Float64 precision") do
      bound_in("BIG = 1e400\nHALF = BIG / 2\n@[Bounds(x: 0.0..HALF)]\ndef ratio(x : Float64)\nend")
    end
  end

  it "FL20: a limit two constants away names the constant that writes the literal" do
    expect_raises(Crystal::TypeException, "limit QUARTER for 'x : Float64' is HALF / 2, and BIG holds 1e400, which overflows at Float64 precision") do
      bound_in("BIG = 1e400\nHALF = BIG / 2\nQUARTER = HALF / 2\n@[Bounds(x: 0.0..QUARTER)]\ndef ratio(x : Float64)\nend")
    end
  end
end

describe "case book: other compile-time cases" do
  it "refuses a limit whose constant is declared with typeof, which no declaration may use" do
    message = "cannot evaluate constant LIMIT for 'x': its value does not match its declared type typeof(1)"
    {"5", "4 + 1"}.each do |value|
      case_outcomes("LIMIT : typeof(1) = #{value}\n@[Bounds(x: 1..LIMIT)]\ndef pick(x : Int32)\nend", message).should eq([message] * 3)
    end
  end

  it "OTH06 (#471): a length bound on Bytes counts bytes" do
    bound = bound_in("#{STUB_WIDE}\n@[Bounds(b: 1..16)]\ndef take(b : Bytes)\nend", "b")
    bound.maximum.should eq(16)
    bound.minimum.should eq(1)
    bound.length?.should be_true
    bound.length_unit.should eq("bytes")
  end

  it "OTH06: a Bytes bound takes the limits of a length: 0 up to Int32::MAX" do
    bound_in("#{STUB_WIDE}\n@[Bounds(b: 0..2147483647)]\ndef take(b : Bytes)\nend", "b").maximum.should eq(Int32::MAX)
    expect_raises(Crystal::TypeException, "outside 0..2147483647") do
      bound_in("#{STUB_WIDE}\n@[Bounds(b: 0..2147483648)]\ndef take(b : Bytes)\nend", "b")
    end
    expect_raises(Crystal::TypeException, "outside 0..2147483647") do
      bound_in("#{STUB_WIDE}\n@[Bounds(b: -1..4)]\ndef take(b : Bytes)\nend", "b")
    end
  end

  it "OTH07 (#473): a negated constant at a range end" do
    bound_in("LIMIT = 5\n@[Bounds(x: -LIMIT..LIMIT)]\ndef take(x : Int32)\nend").minimum.should eq(-5)
  end

  it "OTH07: a negated constant in a list, on a float, and under an exclusive end" do
    bound_in("LIMIT = 5\n@[Bounds(x: [-LIMIT, LIMIT])]\ndef take(x : Int32)\nend").list_of_values.should eq([-5_i128, 5_i128])
    bound_in("HALF = 0.5\n@[Bounds(x: -HALF..HALF)]\ndef take(x : Float64)\nend").minimum.should eq(-0.5)
    bound_in("LIMIT = 5\n@[Bounds(x: -LIMIT...0)]\ndef take(x : Int32)\nend").maximum.should eq(-1)
  end

  it "OTH07: refuses the negation of an unsigned constant, a doubled minus and a negated type, each by name" do
    expect_raises(Crystal::TypeException, "cannot evaluate constant -LIMIT for 'x': LIMIT is unsigned, and an unsigned number has no negative") do
      bound_in("LIMIT = 5_u8\n@[Bounds(x: -LIMIT..5)]\ndef take(x : Int32)\nend")
    end
    expect_raises(Crystal::TypeException, "a range end for 'x' must be a number literal, a constant path or a negated constant path, not -") do
      bound_in("LIMIT = 5\n@[Bounds(x: - -LIMIT..5)]\ndef take(x : Int32)\nend")
    end
    expect_raises(Crystal::TypeException, "expected a number or a constant for 'x', got type Int32") do
      bound_in("@[Bounds(x: -Int32..5)]\ndef take(x : Int32)\nend")
    end
  end

  it "OTH07: the negation of the lowest value of a signed type overflows by name" do
    expect_raises(Crystal::TypeException, "cannot evaluate constant -LOWEST for 'x': Arithmetic overflow") do
      bound_in("LOWEST = -128_i8\n@[Bounds(x: -LOWEST..5)]\ndef take(x : Int32)\nend")
    end
  end
end

describe Crystal::BoundsAnnotation do
  describe "#bytes?" do
    it "is true for a Bytes field" do
      bound_in("#{STUB_WIDE}\n@[Bounds(b: 1..16)]\ndef take(b : Bytes)\nend", "b").bytes?.should be_true
    end

    context "at the boundary" do
      it "is true for Slice(UInt8) written out and false for a String or an Array(UInt8)" do
        bound_in("#{STUB_WIDE}\n@[Bounds(b: 1..16)]\ndef take(b : Slice(UInt8))\nend", "b").bytes?.should be_true
        bound_in("@[Bounds(b: 1..16)]\ndef take(b : String)\nend", "b").bytes?.should be_false
        bound_in("@[Bounds(b: 1..16)]\ndef take(b : Array(UInt8))\nend", "b").bytes?.should be_false
      end
    end

    context "just past the boundary" do
      it "refuses a range on a slice of any other element" do
        expect_raises(Crystal::TypeException, "a range applies to numbers, String characters, Array items or Bytes; 'b' is Slice(Int8)") do
          bound_in("#{STUB_WIDE}\n@[Bounds(b: 1..16)]\ndef take(b : Slice(Int8))\nend", "b")
        end
      end
    end
  end

  describe "#length_unit" do
    it "counts characters for a String" do
      bound_in("@[Bounds(x: 1..2)]\ndef take(x : String)\nend").length_unit.should eq("characters")
    end

    context "at the boundary" do
      it "counts items for an Array and bytes for Bytes" do
        bound_in("@[Bounds(x: 1..2)]\ndef take(x : Array(Int32))\nend").length_unit.should eq("items")
        bound_in("#{STUB_WIDE}\n@[Bounds(x: 1..2)]\ndef take(x : Bytes)\nend").length_unit.should eq("bytes")
      end
    end

    context "just past the boundary" do
      it "refuses a range on a type that has no length and is no number" do
        expect_raises(Crystal::TypeException, "a range applies to numbers, String characters, Array items or Bytes; 'x' is Symbol") do
          bound_in("@[Bounds(x: 1..2)]\ndef take(x : Symbol)\nend")
        end
      end
    end
  end

  describe ".constant_path" do
    it "returns the path a limit names" do
      Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("LIMIT")).to_s.should eq("LIMIT")
    end

    context "at the boundary" do
      it "returns the path one minus sign negates, namespaced or global" do
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("-LIMIT")).to_s.should eq("LIMIT")
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("-::Sizes::LIMIT")).to_s.should eq("::Sizes::LIMIT")
      end
    end

    context "just past the boundary" do
      it "returns nil for any other expression, which a range end then refuses" do
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("- -LIMIT")).should be_nil
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("+LIMIT")).should be_nil
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("LIMIT - 1")).should be_nil
        Crystal::BoundsAnnotation.constant_path(Crystal::Parser.parse("-1")).should be_nil
        expect_raises(Crystal::TypeException, "must be a number literal, a constant path or a negated constant path, not +LIMIT") do
          bound_in("LIMIT = 5\n@[Bounds(x: +LIMIT..9)]\ndef take(x : Int32)\nend")
        end
      end
    end
  end
end

private def annotation_named(name : String, global : Bool = false) : Crystal::Annotation
  Crystal::Annotation.new(Crystal::Path.new(name.split("::"), global))
end

# Runs the body check on *body_code*, parsed on its own, in the program
# *program_code* declares.
private def check_body(program_code : String, body_code : String, scope_name : String? = nil) : Nil
  program = top_level_semantic(program_code).program
  scope = scope_name ? program.types[scope_name] : program
  body = Crystal::UnreadBody.new(parse(body_code), scope, scope)
  Crystal::CheckAnnotationsInsideBodies.new(program, [body], program.list_of_macros_holding_annotations, program.names_of_aliases).perform
end

describe Crystal::Program do
  describe "#refuse_misplaced_bounds" do
    it "accepts a declared annotation" do
      program = top_level_semantic("annotation Mark\nend").program
      program.refuse_misplaced_bounds(annotation_named("Mark"), program).should be_nil
    end

    context "at the boundary" do
      it "accepts a namespace's own Bounds read from inside the namespace" do
        program = top_level_semantic("module Mine\nannotation Bounds\nend\nend").program
        program.refuse_misplaced_bounds(annotation_named("Bounds"), program.types["Mine"]).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses Bounds by any name that reaches it, and leaves a name that does not exist alone" do
        program = top_level_semantic("alias MyBounds = Bounds\nmodule Mine\nannotation Bounds\nend\nend").program
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { program.refuse_misplaced_bounds(annotation_named("Bounds"), program) }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { program.refuse_misplaced_bounds(annotation_named("MyBounds"), program) }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { program.refuse_misplaced_bounds(annotation_named("Bounds", global: true), program.types["Mine"]) }
        program.refuse_misplaced_bounds(annotation_named("NoSuchAnnotation"), program).should be_nil
      end
    end
  end

  describe "#names_bounds_annotation?" do
    it "is true for Bounds read from the top level" do
      program = top_level_semantic("module Mine\nend").program
      program.names_bounds_annotation?(Crystal::Path.new("Bounds"), program).should be_true
    end

    context "at the boundary" do
      it "is true for the global path and for an alias, and false for a namespace's own Bounds" do
        program = top_level_semantic("alias MyBounds = Bounds\nmodule Mine\nannotation Bounds\nend\nend").program
        program.names_bounds_annotation?(Crystal::Path.global("Bounds"), program.types["Mine"]).should be_true
        program.names_bounds_annotation?(Crystal::Path.new("MyBounds"), program.types["Mine"]).should be_true
        program.names_bounds_annotation?(Crystal::Path.new("Bounds"), program.types["Mine"]).should be_false
      end
    end

    context "just past the boundary" do
      it "is false for a name that does not exist" do
        program = top_level_semantic("module Mine\nend").program
        program.names_bounds_annotation?(Crystal::Path.new("NoSuchAnnotation"), program).should be_false
      end
    end
  end

  describe "#check_annotations_inside" do
    it "accepts a body whose annotations are declared" do
      program = top_level_semantic("annotation Mark\nend").program
      program.check_annotations_inside([Crystal::UnreadBody.new(parse("def read\n@[Mark]\ny = 1\ny\nend"), program, program)]).should be_nil
    end

    context "at the boundary" do
      it "accepts no bodies, and a body that holds no annotation" do
        program = top_level_semantic("annotation Mark\nend").program
        program.check_annotations_inside([] of Crystal::UnreadBody).should be_nil
        program.check_annotations_inside([Crystal::UnreadBody.new(parse("def read\n1\nend"), program, program)]).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses Bounds inside a body" do
        program = top_level_semantic("annotation Mark\nend").program
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") do
          program.check_annotations_inside([Crystal::UnreadBody.new(parse("def read\n@[Bounds(x: 1..2)]\ny = 1\ny\nend"), program, program)])
        end
      end
    end
  end
end

describe Crystal::CheckAnnotationsInsideBodies do
  describe "#perform" do
    it "accepts a declared annotation in a body, on a parameter and in macro text" do
      check_body("annotation Mark\nend", "def read(@[Mark] x)\n@[Mark]\ny = 1\n{% begin %}\n@[Mark]\nz = 1\n{% end %}\nend").should be_nil
    end

    context "at the boundary" do
      it "accepts a call to a macro whose text writes another annotation, and a method call of a Bounds-writing macro's name" do
        check_body("annotation Mark\nend\nmacro limits\n@[Mark]\ny = 1\nend", "def read\nlimits\nend").should be_nil
        check_body("macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\nmacro limits\n@[Deprecated]\ny = 1\nend", "def read\nlimits\nend").should be_nil
        check_body("macro tag(name)\n@[{{ name.id }}]\ny = 1\nend\nclass Holder\ndef self.tag(name)\n1\nend\nend", "def read\nHolder.tag(1)\nend").should be_nil
        check_body("macro limits\n@[Bounds(x: 1..2)]\ndef made(x : Int32)\nend\nend\nclass Holder\ndef self.limits\n1\nend\nend", "def read\nHolder.limits\nend").should be_nil
      end

      it "reads macro text only: the condition of {% if %}, the list of {% for %} and a {{ }} expression are macro code" do
        check_body("", %(def read\n@[Deprecated]\ny = 1\n{% if "@[Bounds]" == "" %}\n1\n{% end %}\n{% for name in ["@[Bounds]"] %}\n2\n{% end %}\n{{ "@[Bounds]" }}\nend)).should be_nil
        # A name or a call inside a macro expression is macro code, not a
        # call the body makes.
        check_body("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend", "def read\n{{ limits }}\nend").should be_nil
        check_body("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend", "def read\n{{ limits() }}\nend").should be_nil
      end

      it "leaves an annotation name a macro expression builds to the pass that expands it" do
        check_body("", %(def read\n{% begin %}\n@[{{ "Bounds".id }}]\ny = 1\n{% end %}\nend)).should be_nil
        check_body("macro tag(name)\n@[{{ name.id }}]\ny = 1\nend", "def read\ntag Deprecated\nend").should be_nil
      end

      it "takes the arguments of another annotation as data" do
        check_body("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend", "def read\n@[Deprecated(limits)]\ny = 1\nend").should be_nil
      end

      it "reads only the methods the parser marked when no macro's text writes Bounds" do
        unmarked = parse("def read\n@[Bounds(x: 1..2)]\n1\nend").as(Crystal::Def)
        unmarked.holds_an_annotation = false
        program = top_level_semantic("").program
        Crystal::CheckAnnotationsInsideBodies.new(program, [Crystal::UnreadBody.new(unmarked, program, program)], Array(Crystal::Macro).new, Set(String).new).perform.should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses Bounds in a body, on a parameter, in macro text and through an alias" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { check_body("", "def read\n@[Bounds(x: 1..2)]\ny = 1\nend") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { check_body("", "def read(@[Bounds(x: 1..2)] x)\nend") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { check_body("", "def read\n{% for i in [1] %}\n@[Bounds(x: 1..2)]\ny = 1\n{% end %}\nend") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { check_body("", "def read\n{% if false %}\n1\n{% else %}\n@[Bounds(x: 1..2)]\ny = 1\n{% end %}\nend") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { check_body("alias MyBounds = Bounds", "def read\n{% begin %}\n@[MyBounds(x: 1..2)]\ny = 1\n{% end %}\nend") }
      end

      it "refuses a call to a macro whose text writes Bounds, found from the body's own type" do
        expect_raises(Crystal::TypeException, "Macro 'limits' writes @[Bounds] at ") { check_body("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend", "def read\nlimits\nend") }
        expect_raises(Crystal::TypeException, "Macro 'limits' writes @[Bounds] at ") { check_body("macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nclass Holder\nend", "def read\nlimits\nend", scope_name: "Holder") }
        expect_raises(Crystal::TypeException, "Macro 'limits' writes @[Bounds] at ") { check_body("class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend", "def read\nlimits\nend", scope_name: "Holder") }
        expect_raises(Crystal::TypeException, "Macro 'limits' writes @[Bounds] at ") { check_body("class Holder\nmacro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\nend", "def read\n::Holder.limits\nend") }
        expect_raises(Crystal::TypeException, "Macro 'limits' writes @[Bounds] at ") { check_body("alias MyBounds = Bounds\nmacro limits\n@[MyBounds(x: 1..2)]\ny = 1\nend", "def read\nlimits\nend") }
      end
    end
  end
end

describe Crystal::Call do
  describe "#lookup_macro" do
    it "finds a macro of the type whose body holds the call" do
      program = top_level_semantic("class Holder\nmacro limits\nend\nend").program
      Crystal::Call.new(nil, "limits").lookup_macro(program.types["Holder"].metaclass).should be_a(Crystal::Macro)
    end

    context "at the boundary" do
      it "finds a top-level macro from inside a type, and nothing for a name no macro has" do
        program = top_level_semantic("macro limits\nend\nclass Holder\nend").program
        Crystal::Call.new(nil, "limits").lookup_macro(program.types["Holder"].metaclass).should be_a(Crystal::Macro)
        Crystal::Call.new(nil, "other").lookup_macro(program.types["Holder"].metaclass).should be_nil
      end
    end

    context "just past the boundary" do
      it "needs a scope: a call the main pass has not reached has none of its own" do
        expect_raises(NilAssertionError) { Crystal::Call.new(nil, "limits").lookup_macro }
      end
    end
  end

  describe "#in_macro_target" do
    it "yields the scope given first" do
      program = top_level_semantic("class Holder\nend").program
      list_of_targets = [] of Crystal::Type
      Crystal::Call.new(nil, "limits").in_macro_target(program.types["Holder"].metaclass) { |target| list_of_targets << target; nil }
      list_of_targets.first.should eq(program.types["Holder"].metaclass)
    end

    context "at the boundary" do
      it "ends with the program, and stops at the first target that answers" do
        program = top_level_semantic("class Holder\nend").program
        list_of_targets = [] of Crystal::Type
        Crystal::Call.new(nil, "limits").in_macro_target(program.types["Holder"].metaclass) { |target| list_of_targets << target; nil }
        list_of_targets.last.should eq(program)
        Crystal::Call.new(nil, "limits").in_macro_target(program.types["Holder"].metaclass) { |target| target.to_s }.should eq("Holder.class")
      end
    end

    context "just past the boundary" do
      it "needs a scope: a call the main pass has not reached has none of its own" do
        expect_raises(NilAssertionError) { Crystal::Call.new(nil, "limits").in_macro_target { |target| target.to_s } }
      end
    end
  end
end
