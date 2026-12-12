require "../../spec_helper"

describe Crystal::BoundsAnnotation do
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

  it "allows length zero, nullable values, negative numbers and scalar alternatives" do
    assert_no_errors <<-CRYSTAL
      @[Bounds(text: 0..0, tags: 0..1, rate: -0.5..0.5, mode: ["a", "b"], returns: :nilable)]
      def accept(text : String, tags : Array(Int32), rate : Float64, mode : String?) : Int32?
      end
      CRYSTAL
  end

  it "allows the exact signed and unsigned limits" do
    assert_no_errors <<-CRYSTAL
      @[Bounds(a: -128..127, b: 0..255, c: 0..4294967295)]
      def limits(a : Int8, b : UInt8, c : UInt32)
      end
      CRYSTAL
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
