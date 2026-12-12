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
      expect_raises(Crystal::TypeException, "expected a range or list and a nonempty rejection message") { checked_bound("Int32", rule) }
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
      expect_raises(Crystal::TypeException, "expected an integer") { checked_bound(type, "#{low}..") }
    end
  end

  it "checks the outermost 128-bit limits and signedness" do
    checked_bound("Int128", "#{Int128::MIN}_i128..#{Int128::MAX}_i128").maximum.should eq(Int128::MAX)
    checked_bound("UInt128", "0..#{UInt128::MAX}_u128").maximum.should eq(UInt128::MAX)
    checked_bound("Int", "#{Int128::MIN}_i128..#{UInt128::MAX}_u128").integer_limits.should eq({Int128::MIN, UInt128::MAX})
    expect_raises(Crystal::TypeException, "outside") { checked_bound("Int128", "0..170141183460469231731687303715884105728_u128") }
    expect_raises(Crystal::TypeException, "outside") { checked_bound("UInt128", "-1..0") }
    expect_raises(Crystal::TypeException, "expected an integer") { checked_bound("Int", "0..") }
    expect_raises(Crystal::SyntaxException, "doesn't fit in an Int128") { checked_bound("Int", "-170141183460469231731687303715884105729_i128..0") }
    expect_raises(Crystal::SyntaxException, "doesn't fit in an UInt128") { checked_bound("Int", "0..340282366920938463463374607431768211456_u128") }
  end

  [
    "Char", "Symbol", "Bool", "Pointer(UInt8)", "Tuple(Int32)", "NamedTuple(key: Int32)",
    "Float32x4", "Int32x4", "StaticArray(UInt8, 2)", "Slice(UInt8)", "Hash(String, Int32)",
    "Proc(Int32)", "Number", "Float", "Reference", "Struct", "Void", "NoReturn",
  ].each do |type|
    it "accepts only a matching nilability marker for a nonnumeric #{type} range" do
      checked_bound(type, ":non_nil").nullable?.should be_false
      expect_raises(Crystal::TypeException, "expected a numeric range") { checked_bound(type, "0..1") }
      expect_raises(Crystal::TypeException, "is :non_nil") { checked_bound(type, ":nilable") }
    end
  end

  it "checks the last finite values and omits nonfinite neighbors at both precisions" do
    {"Float32" => Float32::MAX.to_s, "Float64" => Float64::MAX.to_s}.each do |type, maximum|
      bound = checked_bound(type, "-#{maximum}..#{maximum}")
      Crystal::BoundsSpecs::Samples.new(bound).refused.should be_empty
      expect_raises(Crystal::TypeException, "expected a numeric range") { checked_bound(type, "0.0..") }
    end
  end

  it "rejects wrong scalar kinds and nonliteral expressions" do
    expect_raises(Crystal::TypeException, "Char literal") { checked_bound("Char", "['a']") }
    expect_raises(Crystal::TypeException, "Symbol literal") { checked_bound("Symbol", "[:a]") }
    expect_raises(Crystal::TypeException, "expected an integer") { checked_bound("Int32", "0..(1 + 1)") }
    expect_raises(Crystal::TypeException, "single type") { checked_bound("String | Int32", "[1]") }
    expect_raises(Crystal::TypeException, "expected a finite limit") { checked_bound("Float32", "0.0..1.0e40") }
  end

  {
    "x: 0..256"       => "outside 0..255",
    "x: -1..255"      => "outside 0..255",
    "x: 0...0"        => "empty range",
    "x: 2..1"         => "empty range",
    "x: 1.1..2.1"     => "expected an integer",
    "x: 1.."          => "expected an integer",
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
    assert_error "@[Bounds]\ndef test\nend", "expects named limits"
    assert_error "@[Bounds(x: 1..2)]\nclass Example\nend", "applies to methods"
    assert_error "@[Bounds(x: 1..2)]\n@[Bounds(x: 2..3)]\ndef test(x : Int32)\nend", "duplicate bound"
  end

  it "rejects negative lengths, incompatible return values and conflicting nilability" do
    assert_error "@[Bounds(x: -1..1)]\ndef test(x : Array(String))\nend", "outside 0.."
    assert_error "@[Bounds(returns: [1])]\ndef test : String\nend", "expected a String literal"
    assert_error "@[Bounds(returns: 0..1)]\ndef test : Bool\nend", "expected a numeric range"
    assert_error "@[Bounds(returns: :non_nil)]\ndef test : String?\nend", "is :nilable"
  end
end
