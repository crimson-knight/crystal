require "../../../spec_helper"

# What the calls the generator writes use from the standard library,
# declared the way the prelude declares it. The generator asks the compiler
# about those calls (which value a parameter refuses, whether a receiver can
# be made), and these examples run without the prelude.
private STUB_CALLS = <<-CRYSTAL
  class Object
    def itself
      self
    end
  end

  {% for name in %w(Int8 Int16 Int32 Int64 Int128 UInt8 UInt16 UInt32 UInt64 UInt128 Float32 Float64) %}
    struct {{name.id}}
      def self.new(value) : {{name.id}}
        made = uninitialized {{name.id}}
        made
      end
    end
  {% end %}

  class String
    def *(times : Int32) : String
      self
    end
  end

  class Array(T)
    def self.new(size : Int32, value : T) : Array(T)
      made = uninitialized Array(T)
      made
    end
  end

  struct Slice(T)
    def self.new(size : Int32) : Slice(T)
      made = uninitialized Slice(T)
      made
    end
  end

  alias Bytes = Slice(UInt8)
  CRYSTAL

# The generator for the bounded methods of *code*, typed by the whole
# semantic pass as the tool types a source.
private def bounds_generator(code : String) : Crystal::BoundsSpecs::Generator
  program = semantic("#{STUB_CALLS}\n#{code}").program
  Crystal::BoundsSpecs::Generator.new(program, program.list_of_bounded_methods)
end

# The generator for *code* compiled with the standard library, for the
# examples that ask the compiler about whole generated calls.
private def bounds_generator_with_prelude(code : String) : Crystal::BoundsSpecs::Generator
  program = semantic(%(require "prelude"\n#{code}), filename: "sample.cr").program
  list_of_methods = program.list_of_bounded_methods.select { |method| method.location.try(&.filename) == "sample.cr" }
  Crystal::BoundsSpecs::Generator.new(program, list_of_methods)
end

private def bound_samples(rule : String, type : String = "Int32") : Crystal::BoundsSpecs::Samples
  program = top_level_semantic("@[Bounds(value: #{rule})]\ndef sample(value : #{type})\nend").program
  bound = Crystal::BoundsAnnotation.from(program.list_of_bounded_methods.first, program)["value"]
  Crystal::BoundsSpecs::Samples.new(bound)
end

private def bounded_doc(rule : String) : Crystal::Doc::Method
  program = top_level_semantic("@[Bounds(text: #{rule})]\ndef display(text : String)\nend", wants_doc: true).program
  generator = Doc::Generator.new(program, ["."])
  Doc::Method.new(generator, generator.program_type, program.list_of_bounded_methods.first, false)
end

describe Crystal::Doc::Generator do
  describe "#doc" do
    it "renders counts" do
      bounded_doc("1..5").formatted_doc.to_s.should contain("1..5 characters")
    end

    context "at the boundary" do
      it "shows an empty string domain" do
        bounded_doc("0..0").formatted_doc.to_s.should contain("0..0 characters")
      end
    end

    context "just past the boundary" do
      it "rejects a negative document limit" do
        expect_raises(Crystal::TypeException, "outside") { bounded_doc("-1..0").formatted_doc }
      end
    end
  end
end

describe Crystal::Doc::Method do
  describe "#bounds" do
    it "returns parameter text" do
      bounded_doc("1...4").bounds.should eq({"text" => "1..3 characters (non-nil)"})
    end

    context "at the boundary" do
      it "keeps a zero length distinct from no bound" do
        bounded_doc("0..0").bounds.should eq({"text" => "0..0 characters (non-nil)"})
      end
    end

    context "just past the boundary" do
      it "rejects an empty range" do
        expect_raises(Crystal::TypeException, "empty range") { bounded_doc("0...0").bounds }
      end
    end
  end

  describe "#to_json" do
    it "includes the explicit constraint" do
      bounded_doc("1..3").to_json.should contain(%("bounds":{"text":"1..3 characters (non-nil)"}))
    end

    context "at the boundary" do
      it "preserves one allowed string" do
        bounded_doc(%(["ok"])).to_json.should contain("one of")
      end
    end

    context "just past the boundary" do
      it "rejects a non-string member" do
        expect_raises(Crystal::TypeException, "String literal") { bounded_doc("[1]").to_json }
      end
    end
  end
end

describe Crystal::BoundsSpecs::Schema do
  describe ".new" do
    it "maps a nullable number" do
      bounds_generator("@[Bounds(r: 0.5..1.0)]\ndef scale(r : Float64?)\nend").schemas.to_json.should contain(%("type":["number","null"]))
    end

    context "at the boundary" do
      it "emits a single null type for a Nil-only field" do
        bounds_generator("@[Bounds(value: :nilable)]\ndef only_nil(value : Nil)\nend")
          .schemas.to_json.should contain(%("value":{"type":"null"}))
      end

      it "keeps an array of zero items" do
        bounds_generator("@[Bounds(r: 0..0)]\ndef scale(r : Array(Bool))\nend").schemas.to_json.should contain(%("maxItems":0))
      end
    end

    context "just past the boundary" do
      it "refuses to invent a schema for a field without a wire type" do
        generator = bounds_generator("@[Bounds(r: :non_nil)]\ndef scale(r : Char)\nend")
        expect_raises(Crystal::BoundsSpecs::Error, "scalar schema for Char") { generator.schemas }
      end
    end
  end

  describe ".items?" do
    it "describes a scalar element" do
      Crystal::BoundsSpecs::Schema.items?(Program.new.int32).try(&.to_json).should eq(%({"type":"integer"}))
    end

    context "at the boundary" do
      it "describes a nilable scalar element with null" do
        program = Program.new
        Crystal::BoundsSpecs::Schema.items?(program.nilable(program.string)).try(&.to_json).should eq(%({"type":["string","null"]}))
      end
    end

    context "just past the boundary" do
      it "returns nil for an element without a wire type, where a field of that type is refused" do
        program = Program.new
        Crystal::BoundsSpecs::Schema.items?(program.object).should be_nil
        Crystal::BoundsSpecs::Schema.items?(program.char).should be_nil
        expect_raises(Crystal::BoundsSpecs::Error, "scalar schema") { Crystal::BoundsSpecs::Schema.scalar_type(program.object) }
      end

      it "leaves the items of such an array open and still states its length" do
        schema = bounds_generator("@[Bounds(r: 0..1)]\ndef scale(r : Array(Object))\nend").schemas.to_json
        schema.should contain(%("r":{"type":"array","minItems":0,"maxItems":1}))
        schema.should_not contain("items\"")
      end
    end
  end

  describe ".scalar_type" do
    it "recognizes floating point values" do
      Crystal::BoundsSpecs::Schema.scalar_type(Program.new.float64).should eq("number")
    end

    context "at the boundary" do
      it "identifies the abstract integer type" do
        Crystal::BoundsSpecs::Schema.scalar_type(Program.new.int).should eq("integer")
      end
    end

    context "just past the boundary" do
      it "rejects a type without a scalar mapping" do
        expect_raises(Crystal::BoundsSpecs::Error, "scalar schema") { Crystal::BoundsSpecs::Schema.scalar_type(Program.new.object) }
      end
    end
  end
end

describe Crystal::BoundsSpecs::Samples do
  describe "#accepted" do
    it "selects both endpoints" do
      bound_samples("1..3").accepted.should eq(["1", "3"])
    end

    context "at the boundary" do
      it "deduplicates a singleton" do
        bound_samples("2..2").accepted.should eq(["2"])
      end
    end

    context "just past the boundary" do
      it "refuses an allocation beyond the example budget" do
        expect_raises(Crystal::BoundsSpecs::Error, "exceeds") { bound_samples("65537..65537", "String").accepted }
      end
    end
  end

  describe "#refused" do
    it "finds a nonmember of an enum" do
      bound_samples("[true]", "Bool").refused.should eq(["false"])
    end

    context "at the boundary" do
      it "finds the first gap after a consecutive prefix of allowed values" do
        bound_samples(%(["", "x", "xx"]), "String").refused.should eq([%("xxx")])
        bound_samples("[true, false]", "Bool").refused.should be_empty
      end

      it "finds the neighbors of each listed value that the list leaves out" do
        bound_samples("[0, 1, 2, 4]", "UInt8").refused.should eq(["UInt8.new(3)", "UInt8.new(5)"])
        bound_samples("[1, 3]").refused.should eq(["0", "2", "4"])
        bound_samples("[0, 255]", "UInt8").refused.should eq(["UInt8.new(1)", "UInt8.new(254)"])
        bound_samples("[0.0]", "Float64").refused.should eq([0.0.prev_float.to_s, 0.0.next_float.to_s, "Float64::NAN"])
      end

      it "leaves out a listed float that is another listed float's neighbor" do
        next_after_one = "1.0000000000000002220446049250313080847263336181640625"
        bound_samples("[1.0, #{next_after_one}]", "Float64").refused.should eq([1.0.prev_float.to_s, 1.0.next_float.next_float.to_s, "Float64::NAN"])
      end

      it "adds NaN to a float range, and the infinity past a limit that is the type's last value" do
        bound_samples("0.0..1.0", "Float64").refused.should eq([0.0.prev_float.to_s, 1.0.next_float.to_s, "Float64::NAN"])
        bound_samples("0.0..1.0", "Float32").refused.last.should eq("Float32::NAN")
        maximum = "#{"%.0f" % Float64::MAX}.0"
        bound_samples("-#{maximum}..#{maximum}", "Float64").refused.should eq(["-Float64::INFINITY", "Float64::INFINITY", "Float64::NAN"])
      end

      it "stops at a type limit" do
        bound_samples("0..254", "UInt8").refused.should eq(["UInt8.new(255)"])
      end
    end

    context "just past the boundary" do
      it "refuses when only the neighbor is too large" do
        expect_raises(Crystal::BoundsSpecs::Error, "exceeds") { bound_samples("65536..65536", "Array(Int32)").refused }
      end
    end
  end

  describe "#result_check" do
    it "checks membership on the returned value" do
      bound_samples("[1, 3]").result_check.should contain("[1, 3].includes?(result)")
    end

    context "at the boundary" do
      it "allows nil on a nullable result" do
        bound_samples("0..1", "String?").result_check.should contain("result.nil? || 0 <= result.size <= 1")
      end
    end

    context "just past the boundary" do
      it "rejects a negative length before emitting the check" do
        expect_raises(Crystal::TypeException, "outside") { bound_samples("-1..0", "String").result_check }
      end
    end
  end

  describe ".default" do
    it "constructs the requested numeric width" do
      Crystal::BoundsSpecs::Samples.default(Program.new.int8).should eq("Int8.new(0)")
    end

    context "at the boundary" do
      it "uses false as a legitimate value" do
        Crystal::BoundsSpecs::Samples.default(Program.new.bool).should eq("false")
      end
    end

    context "just past the boundary" do
      it "refuses Object and Value as an element or bounded fixture" do
        program = Program.new
        expect_raises(Crystal::BoundsSpecs::Error, "provide a scalar fixture for Object") { Crystal::BoundsSpecs::Samples.default(program.object) }
        expect_raises(Crystal::BoundsSpecs::Error, "provide a scalar fixture for Value") { Crystal::BoundsSpecs::Samples.default(program.value) }
      end
    end
  end

  describe ".unbounded_default" do
    it "uses the scalar fixture for a type that does not accept nil" do
      Crystal::BoundsSpecs::Samples.unbounded_default(Program.new.int8).should eq("Int8.new(0)")
    end

    context "at the boundary" do
      it "holds Object and Value at nil, which they accept" do
        program = Program.new
        Crystal::BoundsSpecs::Samples.unbounded_default(program.object).should eq("nil")
        Crystal::BoundsSpecs::Samples.unbounded_default(program.value).should eq("nil")
      end
    end

    context "just past the boundary" do
      it "refuses a reference type that does not accept nil" do
        expect_raises(Crystal::BoundsSpecs::Error, "fixture") { Crystal::BoundsSpecs::Samples.unbounded_default(Program.new.reference) }
      end
    end
  end
end

describe Crystal::BoundsSpecs::Generator do
  describe "#schemas" do
    it "emits a qualified result" do
      bounds_generator("@[Bounds(returns: 0..1)]\ndef size : Int32\nend").schemas["::size"].has_key?("returns").should be_true
    end

    context "at the boundary" do
      it "describes a single point" do
        bounds_generator("@[Bounds(x: 0..0)]\ndef a(x : Int32)\nend").schemas.to_json.should contain(%("maximum":0))
      end
    end

    context "just past the boundary" do
      it "prevents overloads from replacing one another" do
        generator = bounds_generator("@[Bounds(x: 0..1)]\ndef read(x : Int32)\nend\n@[Bounds(x: 1..2)]\ndef read(x : String)\nend")
        expect_raises(Crystal::BoundsSpecs::Error, "ambiguous") { generator.schemas }
      end
    end
  end

  describe "#specs" do
    it "uses a relative require" do
      bounds_generator("@[Bounds(x: 1..3)]\ndef a(x : Int32)\nend").specs("./foo").should contain(%(require "./foo"))
    end

    context "at the boundary" do
      it "calls a return-only method once" do
        bounds_generator("@[Bounds(returns: :non_nil)]\ndef title : String\nend").specs("./foo").should contain("result = title()")
      end
    end

    context "just past the boundary" do
      it "refuses to guess an unrestricted fixture" do
        generator = bounds_generator("@[Bounds(returns: 1..2)]\ndef read(arg) : Int32\nend")
        expect_raises(Crystal::BoundsSpecs::Error, "missing fixture") { generator.specs("./foo") }
      end
    end
  end

  it "derives inclusive examples, both outside neighbors, nil and omission independently" do
    generator = bounds_generator <<-CRYSTAL
      @[Bounds(count: 1...4, returns: 2..6)]
      def twice(count : Int32) : Int32
        count * 2
      end
      CRYSTAL
    specs = generator.specs("./example")
    specs.should contain("result = twice(count: 1)")
    specs.should contain("result = twice(count: 3)")
    specs.should contain("2 <= result <= 6")
    specs.should contain(%(expect_raises(::ArgumentError) { twice(count: 0) }.message.should eq("Invalid count")))
    specs.should contain(%(expect_raises(::ArgumentError) { twice(count: 4) }.message.should eq("Invalid count")))
    specs.should contain(%|expect_bounds_diagnostic("twice(count: false)"|)
    specs.should contain(%|expect_bounds_diagnostic("twice(count: nil)"|)
    specs.should contain(%|expect_bounds_diagnostic("twice()"|)
    generator.schemas.to_json.should contain(%("count":{"type":"integer","minimum":1,"maximum":3}))
  end

  it "keeps other parameters valid and includes null in nullable enums" do
    generator = bounds_generator <<-CRYSTAL
      class Example
        @[Bounds(text: 1..2, tags: 0..1, mode: ["a", "b"], returns: 1...4)]
        def self.check(text : String, tags : Array(Int32), mode : String? = nil) : Int32
          text.size + tags.size
        end
      end
      CRYSTAL
    specs = generator.specs("./example")
    specs.should contain(%(text: "é" * 0, tags: Array(Int32).new(0, Int32.new(0)), mode: "a"))
    specs.should contain(%(text: "é" * 1, tags: Array(Int32).new(2, Int32.new(0)), mode: "a"))
    specs.should contain("accepts mode = nil")
    specs.should contain("uses the default for mode")
    specs.should_not contain("refuses missing mode")
    schema = generator.schemas.to_json
    schema.should contain(%("Example.check"))
    schema.should contain(%("minLength":1,"maxLength":2))
    schema.should contain(%("minItems":0,"maxItems":1,"items":{"type":"integer"}))
    schema.should contain(%("type":["string","null"],"enum":["a","b",null]))
    schema.should contain(%("returns":{"type":"integer","minimum":1,"maximum":3}))
  end

  it "uses the adjacent floating point values and skips unrepresentable integer neighbors" do
    specs = bounds_generator(<<-CRYSTAL).specs("./example")
      @[Bounds(ratio: 0.5..0.5, code: 0..255)]
      def read(ratio : Float64, code : UInt8)
      end
      CRYSTAL
    specs.should contain("ratio: #{0.5.prev_float}")
    specs.should contain("ratio: #{0.5.next_float}")
    specs.should contain("UInt8.new(255)")
    specs.should_not contain("UInt8.new(256)")
    specs.should_not contain("UInt8.new(-1)")
  end

  it "limits generated allocations and still exports the full schema" do
    generator = bounds_generator("@[Bounds(s: 1..65536)]\ndef read(s : String)\nend")
    generator.schemas.to_json.should contain(%("maxLength":65536))
    expect_raises(Crystal::BoundsSpecs::Error, "exceeds 65536") { generator.specs("./example") }
    bounds_generator("@[Bounds(s: 1..65535)]\ndef read(s : String)\nend")
      .specs("./example").should contain(%("é" * 65536))
  end

  it "retains all 128 unsigned bits in JSON and respects exclusive neighbors" do
    code = "@[Bounds(x: 0..#{UInt128::MAX}_u128)]\ndef widest(x : UInt128)\nend"
    bounds_generator(code).schemas.to_json.should contain(%("maximum":#{UInt128::MAX}))
    bound_samples("0..#{UInt128::MAX}_u128", "UInt128").refused.should be_empty
    bound_samples("#{Int128::MIN}_i128..#{UInt128::MAX}_u128", "Int").refused.should be_empty
    bound_samples("#{Int128::MAX}_i128...170141183460469231731687303715884105728_u128", "Int").accepted.should eq(["#{Int128::MAX}_i128"])
    bound_samples("#{Int128::MAX}_i128..#{Int128::MAX}_i128", "Int").refused.should eq(["#{Int128::MAX - 1}_i128", "170141183460469231731687303715884105728_u128"])
  end

  it "preserves the maximum String and Array counts without allocating them" do
    generator = bounds_generator <<-CRYSTAL
      @[Bounds(text: 2147483647..2147483647, items: 2147483647..2147483647)]
      def edges(text : String, items : Array(UInt8))
      end
      CRYSTAL
    schema = generator.schemas.to_json
    schema.should contain(%("minLength":2147483647,"maxLength":2147483647))
    schema.should contain(%("minItems":2147483647,"maxItems":2147483647))
    expect_raises(Crystal::BoundsSpecs::Error, "generated length 2147483647 exceeds 65536") { generator.specs("./edges") }
  end

  it "detects competing class methods inherited from an ancestor" do
    generator = bounds_generator <<-CRYSTAL
      class Parent
        def self.read(value : Bool = false)
        end
      end
      class Child < Parent
        @[Bounds(value: 1..2)]
        def self.read(value : Int32)
        end
      end
      CRYSTAL
    expect_raises(Crystal::BoundsSpecs::Error, "ambiguous overloaded specs for Child.read") { generator.specs("./sample") }
  end

  it "keeps nullable item schemas and nil fixtures separate from array nilability" do
    generator = bounds_generator("@[Bounds(a: 0..1)]\ndef read(a : Array(String?)?)\nend")
    generator.specs("./sample").should contain("read(a: Array(String | Nil).new(1, nil))")
    schema = generator.schemas.to_json
    schema.should contain(%("type":["array","null"]))
    schema.should contain(%("items":{"type":["string","null"]}))
  end

  it "describes typed counts and nil markers in HTML and JSON alongside prose" do
    program = top_level_semantic(<<-CRYSTAL, wants_doc: true).program
      # Count selected items.
      @[Bounds(tags: {0...3, "Bad list"}, flag: :non_nil, returns: :nilable)]
      def chosen("tag-list" tags : Array(Bool)?, flag : Bool) : String?
      end
      CRYSTAL
    generator = Doc::Generator.new(program, ["."])
    method = Doc::Method.new(generator, generator.program_type, program.list_of_bounded_methods.first, false)
    html = method.formatted_doc || fail "expected bounds"
    html.should contain("Count selected items.")
    html.should contain("<code>tags</code> 0..2 items or nil")
    html.should contain("<code>flag</code> Bool (non-nil)")
    html.should contain("<code>returns</code> String or nil")
    html.should contain("<code>tags</code> 0..2 items or nil; raises ::ArgumentError: &quot;Bad list&quot;")
    method.to_json.should contain(%("bounds":{"tags":"0..2 items or nil; raises ::ArgumentError: \\"Bad list\\"","flag":"Bool (non-nil)","returns":"String or nil"}))
  end

  it "emits at the allocation edge and rejects the first excessive item or character" do
    ["Array(UInt8)", "String"].each do |type|
      bound_samples("0..65535", type).refused.first.should contain("65536")
      bound_samples("65536..65536", type).accepted.first.should contain("65536")
      expect_raises(Crystal::BoundsSpecs::Error, "generated length 65537 exceeds 65536") { bound_samples("0..65536", type).refused }
      expect_raises(Crystal::BoundsSpecs::Error, "generated length 65537 exceeds 65536") { bound_samples("65537..65537", type).accepted }
    end
  end

  it "rejects a bounded multi-type fixture even if nil or false would match" do
    generator = bounds_generator("@[Bounds(value: :non_nil)]\ndef read(value : String | Bool)\nend")
    expect_raises(Crystal::BoundsSpecs::Error, "single fixture type") { generator.specs("./sample") }
    expect_raises(Crystal::BoundsSpecs::Error, "scalar schema") { generator.schemas }
    generator = bounds_generator("@[Bounds(value: :nilable)]\ndef read(value : String | Bool | Nil)\nend")
    generator.specs("./sample").should contain(%|expect_bounds_diagnostic("read(value: 'w')"|)
    expect_raises(Crystal::BoundsSpecs::Error, "scalar schema") { generator.schemas }
    generator = bounds_generator("@[Bounds(returns: 0..1)]\ndef read(value : Int32 | String) : Int32\nend")
    expect_raises(Crystal::BoundsSpecs::Error, "scalar fixture") { generator.specs("./sample") }
  end

  it "holds a required unbounded Object or Value parameter at nil" do
    specs = bounds_generator("@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : Object, z : Value)\nend").specs("./sample")
    specs.should contain("pick(x: 1, y: nil, z: nil)")
    specs.should contain("pick(x: 2, y: nil, z: nil)")
  end

  it "finds a wrong-type probe for a type that accepts Bool, String and Char" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef select_value(x : Bool | String | Char | Nil)\nend").specs("./sample")
    specs.should contain(%|it "refuses the wrong type for x"|)
    specs.should contain(%|expect_bounds_diagnostic("select_value(x: :wrong.itself)"|)
  end

  it "says in the spec why a parameter has no wrong-type probe" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef take(x : Object)\nend").specs("./sample")
    specs.should_not contain("refuses the wrong type for x")
    specs.should contain("  # No wrong-type probe for x: the compiler accepts every value tried for Object")
  end

  it "distinguishes marker fixtures from unsupported wire types" do
    {"Char" => "'x'", "Symbol" => ":x"}.each do |type, fixture|
      generator = bounds_generator("@[Bounds(value: :non_nil)]\ndef edge(value : #{type})\nend")
      generator.specs("./sample").should contain("edge(value: #{fixture})")
      expect_raises(Crystal::BoundsSpecs::Error, "scalar schema for #{type}") { generator.schemas }
    end
  end

  {
    "private def read(value : Int32)"   => "public concrete method",
    "protected def read(value : Int32)" => "public concrete method",
    "def read(value : Int32, *others)"  => "public concrete method",
    "def read(value : Int32, **others)" => "public concrete method",
    "def read(value : Int32, &block)"   => "public concrete method",
    "def read=(value : Int32)"          => "ordinary method name",
  }.each do |signature, reason|
    it "refuses unsupported signature #{signature}" do
      generator = bounds_generator("class Reader\n@[Bounds(value: 1..2)]\n#{signature}\nend\nend")
      expect_raises(Crystal::BoundsSpecs::Error, reason) { generator.specs("./sample") }
    end
  end

  ["abstract class Shape", "module Shape", "class Shape(T)"].each do |declaration|
    it "rejects an unconstructible receiver in #{declaration}" do
      generator = bounds_generator("#{declaration}\n@[Bounds(value: 1..2)]\ndef read(value : Int32)\nend\nend")
      expect_raises(Crystal::BoundsSpecs::Error, "concrete receiver") { generator.specs("./sample") }
    end
  end

  it "distinguishes invalid source labels from a missing label on a synthesized argument" do
    expect_raises(Crystal::SyntaxException, %(unexpected token: "_")) do # Crystal lexer diagnostic. secret-scan-gate:allow
      bounds_generator("@[Bounds(value: 1..2)]\ndef read(_ value : Int32)\nend")
    end
    expect_raises(Crystal::SyntaxException, "external parameter name cannot be empty") do
      bounds_generator("@[Bounds(value: 1..2)]\ndef read(\"\" value : Int32)\nend")
    end
    program = top_level_semantic("@[Bounds(value: 1..2)]\ndef read(value : Int32)\nend").program
    generator = Crystal::BoundsSpecs::Generator.new(program, program.list_of_bounded_methods)
    argument = program.list_of_bounded_methods.first.args.first
    generator.specs("./sample").should contain("read(value: 1)")
    argument.external_name = ""
    expect_raises(Crystal::BoundsSpecs::Error, "expected a named argument for 'value'") { generator.specs("./sample") }
    argument.external_name = "value-label"
    generator.specs("./sample").should contain(%(read("value-label": 1)))
  end
end

private AMBER_SHAPED = <<-CRYSTAL
  class ArgumentError < Exception
  end
  module Amber::Exceptions
    class ConfigurationError < Exception
    end
  end
  class Pool
    MIN_BUFFER_BYTESIZE = 4_096_u32
    MAX_BUFFER_BYTESIZE = MIN_BUFFER_BYTESIZE * 256
    private MODE_READ = 1
    private MODE_WRITE = 2
    LIMIT = 10

    @[Bounds(value: {MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE, "between 4096 and 1048576, got %{value}"}, returns: MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE)]
    def self.buffer(value : UInt32) : UInt32
      value
    end

    @[Bounds(port: {1..65_535, Amber::Exceptions::ConfigurationError, "server.port must be between 1 and 65535, got %{value}"})]
    def self.port(port : Int64) : Int32
      port.to_i32
    end

    @[Bounds(mode: [MODE_READ, MODE_WRITE], count: 0...LIMIT)]
    def self.open(mode : Int32, count : Int32)
    end
  end
  CRYSTAL

private def pool_method(name : String) : {Crystal::Program, Crystal::Def}
  program = top_level_semantic(AMBER_SHAPED, wants_doc: true).program
  {program, program.list_of_bounded_methods.find! { |method| method.name == name }}
end

describe "named limits, exception classes and refused values" do
  it "exports evaluated constant limits" do
    program, method = pool_method("buffer")
    generator = Crystal::BoundsSpecs::Generator.new(program, [method])
    schema = generator.schemas.to_json
    schema.should contain(%("value":{"type":"integer","minimum":4096,"maximum":1048576}))
    schema.should contain(%("returns":{"type":"integer","minimum":4096,"maximum":1048576}))
    specs = generator.specs("./pool")
    specs.should contain("Pool.buffer(value: UInt32.new(4096))")
    specs.should contain("Pool.buffer(value: UInt32.new(1048576))")
    specs.should contain("refused = UInt32.new(4095)")
    specs.should contain("refused = UInt32.new(1048577)")
    specs.should_not contain("MIN_BUFFER_BYTESIZE")

    program, method = pool_method("open")
    specs = Crystal::BoundsSpecs::Generator.new(program, [method]).specs("./pool")
    specs.should contain("accepts mode = 1")
    specs.should contain("accepts mode = 2")
    specs.should contain("refuses mode = 0")
    specs.should contain("refuses mode = 3")
    specs.should contain("accepts count = 9")
    specs.should contain("refuses count = 10")
    specs.should_not contain("MODE_READ")
  end

  it "renders constant names beside their values" do
    program = top_level_semantic(<<-CRYSTAL, wants_doc: true).program
      MIN_BUFFER_BYTESIZE = 4096
      MAX_BUFFER_BYTESIZE = MIN_BUFFER_BYTESIZE * 256
      LIMIT = 10
      MODE_READ = 1
      @[Bounds(text: MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE, count: 1...LIMIT, mode: [MODE_READ, 3], ratio: 0.0...LIMIT)]
      def display(text : String, count : Int32, mode : Int32?, ratio : Float64)
      end
      CRYSTAL
    generator = Doc::Generator.new(program, ["."])
    method = Doc::Method.new(generator, generator.program_type, program.list_of_bounded_methods.first, false)
    method.bounds.should eq({
      "text"  => "MIN_BUFFER_BYTESIZE (4096)..MAX_BUFFER_BYTESIZE (1048576) characters (non-nil)",
      "count" => "1...LIMIT (10) (non-nil)",
      "mode"  => "one of MODE_READ (1), 3 or nil",
      "ratio" => "0.0...LIMIT (10.0) (non-nil)",
    })
    method.formatted_doc.to_s.should contain("<code>text</code> MIN_BUFFER_BYTESIZE (4096)..MAX_BUFFER_BYTESIZE (1048576) characters (non-nil)")
  end

  it "emits the named exception class in refusals" do
    program, method = pool_method("port")
    specs = Crystal::BoundsSpecs::Generator.new(program, [method]).specs("./pool")
    specs.should contain("refused = Int64.new(0)")
    specs.should contain(%(expect_raises(::Amber::Exceptions::ConfigurationError) { Pool.port(port: refused) }.message.should eq("server.port must be between 1 and 65535, got \#{refused}")))
    specs.should contain("refused = Int64.new(65536)")
    bounds_generator("@[Bounds(x: 1..2)]\ndef a(x : Int32)\nend").specs("./a").should contain(%(expect_raises(::ArgumentError) { a(x: 0) }.message.should eq("Invalid x")))
    named = bounds_generator(%(class ArgumentError < Exception\nend\n@[Bounds(x: {1..2, ArgumentError, "m"})]\ndef a(x : Int32)\nend)).specs("./a")
    named.should eq(bounds_generator(%(class ArgumentError < Exception\nend\n@[Bounds(x: {1..2, "m"})]\ndef a(x : Int32)\nend)).specs("./a"))
    bounds_generator(%(@[Bounds(x: {1..2, Exception})]\ndef a(x : Int32)\nend)).specs("./a").should contain(%(expect_raises(::Exception) { a(x: 3) }.message.should eq("Invalid x")))
  end

  it "refuses a file-private exception class" do
    {
      "private class Secret < Exception\nend"                     => "exception class Secret for 'x' is private to its file",
      "private module Hidden\nclass Secret < Exception\nend\nend" => "exception class Hidden::Secret for 'x' is private to its file",
    }.each do |declaration, message|
      name = declaration.includes?("Hidden") ? "Hidden::Secret" : "Secret"
      code = "#{declaration}\n@[Bounds(x: {1..2, #{name}})]\ndef read(x : Int32)\nend"
      program = top_level_semantic(parse(code, filename: "secret.cr")).program
      generator = Crystal::BoundsSpecs::Generator.new(program, program.list_of_bounded_methods)
      expect_raises(Crystal::BoundsSpecs::Error, message) { generator.specs("./secret") }
      generator.schemas.to_json.should contain(%("x":{"type":"integer","minimum":1,"maximum":2}))
    end
    code = "class Outer\nprivate class Secret < Exception\nend\n@[Bounds(x: {1..2, Secret})]\ndef self.read(x : Int32)\nend\nend"
    expect_raises(Crystal::BoundsSpecs::Error, "exception class Outer::Secret for 'x' is private to Outer") { bounds_generator(code).specs("./outer") }
  end

  it "renders the exception class and message" do
    program, method = pool_method("port")
    generator = Doc::Generator.new(program, ["."])
    doc = Doc::Method.new(generator, generator.program_type, method, false)
    description = %(1..65535 (non-nil); raises ::Amber::Exceptions::ConfigurationError: "server.port must be between 1 and 65535, got %{value}")
    doc.bounds.should eq({"port" => description})
    doc.formatted_doc.to_s.should contain(HTML.escape(description))
    program = top_level_semantic(%(class ArgumentError < Exception\nend\n@[Bounds(x: {1..2, "Bad x"}, y: {1..2, ArgumentError}, z: 1..2)]\ndef read(x : Int32, y : Int32, z : Int32)\nend), wants_doc: true).program
    generator = Doc::Generator.new(program, ["."])
    Doc::Method.new(generator, generator.program_type, program.list_of_bounded_methods.first, false).bounds.should eq({
      "x" => %(1..2 (non-nil); raises ::ArgumentError: "Bad x"),
      "y" => %(1..2 (non-nil); raises ::ArgumentError: "Invalid y"),
      "z" => "1..2 (non-nil)",
    })
  end

  it "keeps the schema free of error details" do
    plain = bounds_generator("@[Bounds(port: 1..65_535)]\ndef port(port : Int64)\nend").schemas.to_json
    program, method = pool_method("port")
    Crystal::BoundsSpecs::Generator.new(program, [method]).schemas.to_json.should eq(plain.sub(%("::port"), %("Pool.port")))
  end

  it "fills every value placeholder" do
    specs = bounds_generator(%(@[Bounds(x: {1..2, "%{value} is out; got %{value}%{value}."})]\ndef a(x : Int32)\nend)).specs("./a")
    specs.should contain(%(refused = 0\n    expect_raises(::ArgumentError) { a(x: refused) }.message.should eq("\#{refused} is out; got \#{refused}\#{refused}.")))
    specs.should contain(%(refused = 3\n))
    specs = bounds_generator(%(@[Bounds(x: {["a"], "%{value}"})]\ndef a(x : String)\nend)).specs("./a")
    specs.should contain(%(refused = ""\n    expect_raises(::ArgumentError) { a(x: refused) }.message.should eq("\#{refused}")))
  end

  it "writes a literal placeholder" do
    specs = bounds_generator(%(@[Bounds(x: {1..2, "literal %%{value}, 100%% \\" \\\\ \\\#{x}"})]\ndef a(x : Int32)\nend)).specs("./a")
    specs.should contain(%(expect_raises(::ArgumentError) { a(x: 0) }.message.should eq("literal %{value}, 100% \\" \\\\ \\\#{x}")))
    specs.should_not contain("refused =")
  end
end

private def bounds_generator_in(code : String, filename : String) : Crystal::BoundsSpecs::Generator
  program = top_level_semantic(parse(code, filename: filename)).program
  Crystal::BoundsSpecs::Generator.new(program, program.list_of_bounded_methods)
end

private def doc_bounds(code : String, name : String) : Hash(String, String)?
  program = top_level_semantic(code, wants_doc: true).program
  generator = Doc::Generator.new(program, ["."])
  method = program.list_of_bounded_methods.find! { |candidate| candidate.name == name }
  Doc::Method.new(generator, generator.program_type, method, false).bounds
end

describe "receivers, nil fixtures and docs" do
  it "generates nil-only cases for :nilable on a class or multi-type union" do
    generator = bounds_generator("class Foo\nend\n@[Bounds(x: :nilable, tag: :nilable)]\ndef read(x : Foo?, tag : Int32 | String | Nil)\nend")
    specs = generator.specs("./sample")
    specs.should contain("read(x: nil, tag: nil)")
    specs.should contain("accepts x = nil")
    specs.should contain("accepts tag = nil")
    specs.should_not contain("Foo.new")
    specs.should contain(%|expect_bounds_diagnostic("read(x: false, tag: nil)"|)
    specs.should contain(%|expect_bounds_diagnostic("read(x: nil, tag: false)"|)
    specs.should contain(%|expect_bounds_diagnostic("read(tag: nil)"|)
  end

  it "holds a bounded nullable parameter at nil while another varies" do
    specs = bounds_generator("@[Bounds(a: 1..2, b: 3..4)]\ndef pair(a : Int32?, b : Int32)\nend").specs("./sample")
    specs.should contain("pair(a: nil, b: 3)")
    specs.should contain("pair(a: nil, b: 4)")
    specs.should contain("pair(a: 1, b: 3)")
    specs.should contain("pair(a: 2, b: 3)")
    specs.should_not contain("pair(a: 1, b: 4)")
  end

  it "holds a defaulted nullable parameter at nil only when :nilable is its one rule, whatever its type" do
    specs = bounds_generator("class Foo\nend\n@[Bounds(n: 1..2, x: :nilable, tag: :nilable)]\ndef read(n : Int32, x : Foo? = nil, tag : Int32 | String | Nil = nil)\nend").specs("./sample")
    specs.should contain("read(n: 1, x: nil, tag: nil)")
    specs.should contain("read(n: 2, x: nil, tag: nil)")
    specs.should_not contain("Foo.new")

    # With a range, the defaulted parameter is held at its first accepted
    # value, so the other parameter's examples run with a real value there.
    specs = bounds_generator("@[Bounds(a: 1..2, b: 3..4)]\ndef pair(b : Int32, a : Int32? = nil)\nend").specs("./sample")
    specs.should contain("pair(b: 3, a: 1)")
    specs.should contain("pair(b: 4, a: 1)")
    specs.should_not contain("pair(b: 4, a: nil)")
  end

  {
    "class Account\ndef initialize(@id : Int32)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"           => "cannot construct a receiver for Account#check: Account.new needs arguments",
    "struct Point\ndef initialize(@x : Int32, @y : Int32)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend" => "cannot construct a receiver for Point#check: Point.new needs arguments",
    "class Hidden\nprivate def self.new\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"                   => "cannot construct a receiver for Hidden#check: Hidden.new is private",
    "class SecretInit\nprivate def initialize\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"             => "cannot construct a receiver for SecretInit#check: SecretInit.new is private",
    "enum Mode\nA\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"                                              => "cannot construct a receiver for Mode#check: Mode is an enum",
    "private class Secret\n@[Bounds(x: 1..2)]\ndef self.check(x : Int32)\nend\nend"                                 => "receiver Secret of Secret.check is private to its file",
    "private module Hidden\nclass Inner\n@[Bounds(x: 1..2)]\ndef self.check(x : Int32)\nend\nend\nend"              => "receiver Hidden::Inner of Hidden::Inner.check is private to its file",
    "class Outer\nprivate class Inner\n@[Bounds(x: 1..2)]\ndef self.check(x : Int32)\nend\nend\nend"                => "receiver Outer::Inner of Outer::Inner.check is private to Outer",
    "private class Secret\nend\n@[Bounds(returns: :non_nil)]\ndef make : Secret\nend"                               => "return type Secret of ::make is private to its file",
  }.each do |code, message|
    it "refuses a receiver the spec cannot construct or see: #{message}" do
      generator = bounds_generator_in(code, "receiver.cr")
      expect_raises(Crystal::BoundsSpecs::Error, message) { generator.specs("./receiver") }
    end
  end

  # The spec file must be able to name every type the method's signature
  # names, at any depth; the tool refuses before writing anything.
  {
    "def secrets : Array(Secret)"                => "return type Array(Secret) of ::secrets names Secret, which is private to its file",
    "def secrets : {Secret, Int32}"              => "of ::secrets names Secret, which is private to its file",
    "def secrets : Hash(String, Secret)"         => "of ::secrets names Secret, which is private to its file",
    "def secrets : NamedTuple(a: Secret)"        => "of ::secrets names Secret, which is private to its file",
    "def secrets : Proc(Secret, Int32)"          => "of ::secrets names Secret, which is private to its file",
    "def secrets : Proc(Int32, Secret)"          => "of ::secrets names Secret, which is private to its file",
    "def secrets : Secret.class"                 => "of ::secrets names Secret, which is private to its file",
    "def secrets : Pointer(Secret)"              => "of ::secrets names Secret, which is private to its file",
    "def secrets : Secret | Int32"               => "of ::secrets names Secret, which is private to its file",
    "def secrets : Array(Array(Secret | Int32))" => "of ::secrets names Secret, which is private to its file",
    "def secrets : Box(Int32)"                   => "return type Box(Int32) of ::secrets names Box(T), which is private to its file",
  }.each do |signature, message|
    it "refuses a return type that names a private type: #{signature}" do
      code = "private class Secret\nend\nprivate class Box(T)\nend\n@[Bounds(returns: :non_nil)]\n#{signature}\nend"
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator_in(code, "hidden.cr").specs("./hidden") }
    end
  end

  it "refuses a parameter type that names a private type, even an unbounded one with a default" do
    code = "private class Secret\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, list : Array(Secret) = [] of Secret)\nend"
    expect_raises(Crystal::BoundsSpecs::Error, "type Array(Secret) of 'list' in ::pick names Secret, which is private to its file") do
      bounds_generator_in(code, "hidden.cr").specs("./hidden")
    end
  end

  # A union collapses to a public parent and an alias resolves to its
  # target, so each type is checked as written.
  {
    "def pick(x : Int32, y : Shown | Secret = Shown.new)"          => "type Shown | Secret of 'y' in ::pick names Secret, which is private to its file",
    "def pick(x : Int32) : Shown | Secret"                         => "return type Shown | Secret of ::pick names Secret, which is private to its file",
    "def pick(x : Int32, y : Array(Shown | Secret) = [] of Shown)" => "type Array(Shown | Secret) of 'y' in ::pick names Secret, which is private to its file",
    "def pick(x : Int32, y : Port = 1)"                            => "type Port of 'y' in ::pick is private to its file",
  }.each do |signature, message|
    it "checks each written type before a union collapses or an alias resolves: #{signature}" do
      code = "class Shown\nend\nprivate class Secret < Shown\nend\nprivate alias Port = Int32\n@[Bounds(x: 1..2)]\n#{signature}\nend"
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator_in(code, "hidden.cr").specs("./hidden") }
    end
  end

  it "names public types at every depth" do
    code = "class Shown\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, list : Array({Shown, Shown.class}) = [] of {Shown, Shown.class}) : Hash(String, Shown)?\nend"
    bounds_generator_in(code, "shown.cr").specs("./shown").should contain("pick(x: 1)")
  end

  # The compiler types `Maker.new` and decides: a splat with a restriction
  # needs an argument, one without takes none.
  {
    "def initialize(*args : Int32)"                => "cannot construct a receiver for Maker#check: Maker.new needs arguments",
    "def initialize(**opts : Int32)"               => "cannot construct a receiver for Maker#check: Maker.new needs arguments",
    "def initialize(first : Int32, *rest : Int32)" => "cannot construct a receiver for Maker#check: Maker.new needs arguments",
    "def initialize(*, size : Int32)"              => "cannot construct a receiver for Maker#check: Maker.new needs arguments",
    "protected def initialize"                     => "cannot construct a receiver for Maker#check: Maker.new is protected",
  }.each do |constructor, message|
    it "refuses a receiver whose only constructor needs arguments or is not public: #{constructor}" do
      code = "class Maker\n#{constructor}\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator(code).specs("./maker") }
    end
  end

  {"def initialize(*args)", "def initialize(**opts)"}.each do |constructor|
    it "constructs a receiver whose untyped splat takes no arguments: #{constructor}" do
      code = "class Maker\n#{constructor}\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"
      bounds_generator(code).specs("./maker").should contain("Maker.new.check(x: 1)")
    end
  end

  it "constructs a receiver whose constructor arguments all have defaults" do
    specs = bounds_generator("class Counter\ndef initialize(@start : Int32 = 0)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend").specs("./counter")
    specs.should contain("Counter.new.check(x: 1)")
    specs = bounds_generator("struct Plain\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend").specs("./plain")
    specs.should contain("Plain.new.check(x: 1)")
  end

  it "calls a class method on an abstract class" do
    specs = bounds_generator("abstract class Base\n@[Bounds(x: 1..2)]\ndef self.check(x : Int32)\nend\nend").specs("./base")
    specs.should contain("Base.check(x: 1)")
    specs.should contain("Base.check(x: 2)")
  end

  it "calls Type.new for a bounded initialize, and refuses one a hand-written self.new stands beside" do
    specs = bounds_generator("class Crate\n@[Bounds(size: 1..2)]\ndef initialize(size : Int32)\nend\nend").specs("./crate")
    specs.should contain(%(describe "Crate.new" do))
    specs.should contain("Crate.new(size: 1)")
    specs.should contain("Crate.new(size: 2)")
    specs.should contain(%(expect_raises(::ArgumentError) { Crate.new(size: 0) }.message.should eq("Invalid size")))
    specs.should contain(%|expect_bounds_diagnostic("Crate.new(size: false)"|)
    specs.should contain(%|expect_bounds_diagnostic("Crate.new()"|)
    generator = bounds_generator("class Crate\n@[Bounds(size: 1..2)]\ndef initialize(size : Int32)\nend\ndef self.new(text : String)\nnew(size: 1)\nend\nend")
    expect_raises(Crystal::BoundsSpecs::Error, "ambiguous overloaded specs for Crate.new") { generator.specs("./crate") }
  end

  it "refuses a bounded initialize the spec cannot reach: private, protected, or on a generic or abstract type" do
    {
      "abstract class Crate\n@[Bounds(size: 1..2)]\ndef initialize(size : Int32)\nend\nend"  => "expected a concrete receiver for Crate.new",
      "class Crate\n@[Bounds(size: 1..2)]\nprivate def initialize(size : Int32)\nend\nend"   => "expected a public concrete method with ordinary parameters: Crate.new",
      "class Crate\n@[Bounds(size: 1..2)]\nprotected def initialize(size : Int32)\nend\nend" => "expected a public concrete method with ordinary parameters: Crate.new",
      "class Crate(T)\n@[Bounds(size: 1..2)]\ndef initialize(size : Int32)\nend\nend"        => "expected a concrete receiver for Crate(T).new",
    }.each do |code, message|
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator(code).specs("./crate") }
    end
  end

  it "names nil once for a Nil-only field and a nilable union" do
    doc_bounds("@[Bounds(n: :nilable, u: :nilable, a: 1..2)]\ndef read(n : Nil, u : Int32 | String | Nil, a : Int32?)\nend", "read").should eq({
      "n" => "Nil",
      "u" => "Int32 | String | Nil",
      "a" => "1..2 or nil",
    })
  end

  it "falls back to crystal-alpha when CRYSTAL_SPEC_COMPILER_BIN is unset" do
    specs = bounds_generator("@[Bounds(x: 1..2)]\ndef a(x : Int32)\nend").specs("./a")
    specs.should contain(%(compiler = ENV.fetch("CRYSTAL_SPEC_COMPILER_BIN", "crystal-alpha")))
  end

  it "drops the bound when a redefinition omits the annotation" do
    code = <<-CRYSTAL
      @[Bounds(x: 1..2)]
      def read(x : Int32)
      end

      def read(x : Int32)
      end

      class Parent
        @[Bounds(x: 1..2)]
        def check(x : Int32)
        end
      end

      class Child < Parent
        def check(x : Int32)
        end
      end
      CRYSTAL
    program = top_level_semantic(code, wants_doc: true).program
    generator = Doc::Generator.new(program, ["."])
    current = program.lookup_defs("read").first
    current.annotation(program.bounds_annotation).should be_nil
    Doc::Method.new(generator, generator.program_type, current, false).bounds.should be_nil
    child = program.types["Child"].lookup_defs_without_parents("check").first
    child.annotation(program.bounds_annotation).should be_nil
    program.list_of_bounded_methods.count(&.next.nil?).should eq(1)
  end

  it "keeps the default ArgumentError top-level when a namespace shadows it" do
    specs = bounds_generator(<<-CRYSTAL).specs("./domain")
      class ArgumentError < Exception
      end

      module MyDomain
        class ArgumentError < Exception
        end

        @[Bounds(a: {1..2, "bad a"}, b: {1..2, ArgumentError, "bad b"})]
        def self.check(a : Int32, b : Int32)
        end
      end
      CRYSTAL
    specs.should contain(%(expect_raises(::ArgumentError) { MyDomain.check(a: 0, b: 1) }.message.should eq("bad a")))
    specs.should contain(%(expect_raises(::MyDomain::ArgumentError) { MyDomain.check(a: 1, b: 0) }.message.should eq("bad b")))
  end
end

# The #442 case book (CASES.md in the PR's evidence folder): one example per
# case the generator decides, named with the case id. Every case is an
# ordinary example.
describe "case book: fixture choice" do
  it "FX01: holds required unbounded Object and Value parameters at nil" do
    specs = bounds_generator("@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : Object, z : Value)\nend").specs("./sample")
    specs.should contain("pick(x: 1, y: nil, z: nil)")
    specs.should contain("pick(x: 2, y: nil, z: nil)")
  end

  {
    "FX02" => {"@[Bounds(x: 0..2)]\ndef take(x : Array(Object)) : Int32\nend", "provide a scalar fixture for Object"},
    "FX03" => {"@[Bounds(x: 0..2)]\ndef take(x : Array(Value)) : Int32\nend", "provide a scalar fixture for Value"},
    "FX04" => {"@[Bounds(x: :non_nil)]\ndef take(x : Array(Object)) : Int32\nend", "provide a scalar fixture for Object"},
    "FX05" => {"@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : Reference)\nend", "provide a scalar fixture for Reference"},
  }.each do |id, (code, message)|
    it "#{id}: refuses a fixture it cannot write: #{message}" do
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator(code).specs("./sample") }
    end
  end

  it "FX06 (#471): -o and --openapi both write for a length bound on Array(Item?)" do
    generator = bounds_generator("class Item\nend\n@[Bounds(x: 0..2)]\ndef take(x : Array(Item?)) : Int32\nend")
    generator.specs("./sample").should contain("take(x: Array(Item | Nil).new(2, nil))")
    generator.schemas.to_json.should contain(%("x":{"type":"array","minItems":0,"maxItems":2}))
  end

  it "FX08: a length bound on Array(Int), an array no call can build, is refused before writing with the compiler's reason" do
    generator = bounds_generator_with_prelude("@[Bounds(x: 0..2)]\ndef take(x : Array(Int)) : Int32\nx.size\nend")
    generator.specs("./sample").should contain("take(x: Array(Int).new(0, 0))")
    expect_raises(Crystal::BoundsSpecs::Error, "cannot write a spec that passes: the generated call take(x: Array(Int).new(0, 0)) does not compile: can't use Int as generic type argument yet, use a more specific type") do
      generator.check_written_calls
    end
  end

  it "OTH06 (#471): a length bound on Bytes gives byte counts at each edge, one past them, and an array of integers" do
    generator = bounds_generator("@[Bounds(b: 1..16)]\ndef take(b : Bytes)\nend")
    specs = generator.specs("./sample")
    specs.should contain("take(b: Bytes.new(1))")
    specs.should contain("take(b: Bytes.new(16))")
    specs.should contain("refuses b = Bytes.new(0)")
    specs.should contain("refuses b = Bytes.new(17)")
    generator.schemas.to_json.should contain(%("b":{"type":"array","minItems":1,"maxItems":16,"items":{"type":"integer"}}))
    doc_bounds("struct Slice(T)\nend\nalias Bytes = Slice(UInt8)\n@[Bounds(b: 1..16)]\ndef take(b : Bytes)\nend", "take").should eq({"b" => "1..16 bytes (non-nil)"})
  end

  it "OTH06: an unbounded Bytes parameter is held at an empty Bytes" do
    bounds_generator("@[Bounds(x: 1..2)]\ndef take(x : Int32, b : Bytes)\nend").specs("./sample").should contain("take(x: 1, b: Bytes.new(0))")
  end
end

describe "case book: wrong-type probe" do
  it "WT01: probes a :nilable union of Bool, String, Char and Nil with a Symbol call" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef select_value(x : Bool | String | Char | Nil)\nend").specs("./sample")
    specs.should contain(%|expect_bounds_diagnostic("select_value(x: :wrong.itself)"|)
  end

  # The compiler types each candidate call and says which value the
  # parameter refuses (#498).
  it "WT02 (#498): probes a :nilable union that also accepts Symbol and Int32 with the first value the compiler refuses" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef take(x : Bool | String | Char | Symbol | Int32 | Nil)\nend").specs("./sample")
    specs.should contain(%|it "refuses the wrong type for x"|)
    specs.should match(/expect_bounds_diagnostic\("take\(x: (UInt|Int|Float)\d+\.new\(1\)\)"/)
    specs.should_not contain("take(x: Int32.new(1))")
  end

  it "WT03 (#498): probes a :nilable union of Bool, String, Char, Symbol and Nil with a number" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef take(x : Bool | String | Char | Symbol | Nil)\nend").specs("./sample")
    specs.should contain(%|expect_bounds_diagnostic("take(x: Int8.new(1))"|)
  end

  it "WT04: says why a :nilable Object parameter has no wrong-type probe" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef take(x : Object)\nend").specs("./sample")
    specs.should_not contain("refuses the wrong type for x")
    specs.should contain("# No wrong-type probe for x: the compiler accepts every value tried for Object")
  end

  it "WT05: probes a union with an enum through a Symbol call, which never autocasts to the enum" do
    specs = bounds_generator("enum Color\nWrong\nend\n@[Bounds(x: :nilable)]\ndef take(x : Bool | String | Char | Color | Nil)\nend").specs("./sample")
    specs.should contain(%|expect_bounds_diagnostic("take(x: :wrong.itself)"|)
  end

  it "WT02: a number parameter that takes every integer width by a union is probed with what is left" do
    specs = bounds_generator("@[Bounds(x: :nilable)]\ndef take(x : Bool | String | Char | Symbol | Int8 | Int16 | Int32 | Int64 | Int128 | UInt8 | UInt16 | UInt32 | UInt64 | UInt128 | Nil)\nend").specs("./sample")
    specs.should contain(%|expect_bounds_diagnostic("take(x: Float32.new(1))"|)
  end
end

describe "case book: visibility" do
  {
    "VIS01" => {"class Public\nend\nprivate class Hidden < Public\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : Public | Hidden = Public.new)\nend", "type Public | Hidden of 'y' in ::pick names Hidden, which is private to its file"},
    "VIS02" => {"class Public\nend\nprivate class Hidden < Public\nend\n@[Bounds(returns: :non_nil)]\ndef result : Public | Hidden\nend", "return type Public | Hidden of ::result names Hidden, which is private to its file"},
    "VIS03" => {"private alias Port = Int32\n@[Bounds(p: 1..2)]\ndef take(p : Port)\nend", "type Port of 'p' in ::take is private to its file"},
    "VIS04" => {"private alias MaybePort = Int32?\n@[Bounds(p: :nilable)]\ndef take(p : MaybePort)\nend", "type MaybePort of 'p' in ::take is private to its file"},
    "VIS06" => {"private class Secret\nend\n@[Bounds(returns: :non_nil)]\ndef secrets : Array(Secret)\nend", "return type Array(Secret) of ::secrets names Secret, which is private to its file"},
    "VIS07" => {"private class Secret\nend\n@[Bounds(returns: :non_nil)]\ndef table : Hash(String, Secret)\nend", "return type Hash(String, Secret) of ::table names Secret, which is private to its file"},
    "VIS08" => {"class Maker\ndef initialize(*args : Int32)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend", "cannot construct a receiver for Maker#check: Maker.new needs arguments"},
    "VIS10" => {"class ProtInit\nprotected def initialize\nend\n@[Bounds(x: 1..2)]\ndef f(x : Int32)\nend\nend", "cannot construct a receiver for ProtInit#f: ProtInit.new is protected"},
    # The written names are followed through an alias into its value (#489).
    "VIS05 (#489)"                => {"class Public\nend\nprivate class Hidden < Public\nend\nalias Result = Public | Hidden\n@[Bounds(x: 1..2)]\ndef pick(x : Int32) : Result\nend", "return type Result of ::pick names Hidden, which is private to its file"},
    "VIS05: an alias of an alias" => {"class Public\nend\nprivate class Hidden < Public\nend\nalias Inner = Public | Hidden\nalias Result = Array(Inner)\n@[Bounds(x: 1..2)]\ndef pick(x : Int32) : Result\nend", "return type Result of ::pick names Hidden, which is private to its file"},
  }.each do |id, (code, message)|
    it "#{id}: refuses before writing: #{message}" do
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator_in(code, "case.cr").specs("./case") }
    end
  end

  it "VIS05: a public alias whose value names only public types is written" do
    code = "class Public\nend\nclass Other < Public\nend\nalias Result = Public | Other\n@[Bounds(x: 1..2)]\ndef pick(x : Int32) : Result\nend"
    bounds_generator_in(code, "case.cr").specs("./case").should contain("pick(x: 1)")
  end

  it "VIS09: constructs a receiver whose constructor takes only **opts" do
    specs = bounds_generator_in("class Maker\ndef initialize(**opts)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend", "case.cr").specs("./case")
    specs.should contain("Maker.new.check(x: 1)")
  end

  it "VIS11 (#468): --openapi leaves a private method out, as the docs do" do
    code = "class Crate\n@[Bounds(x: 1..2)]\ndef shown(x : Int32)\nend\n@[Bounds(x: 1..2)]\nprivate def hidden(x : Int32)\nend\n@[Bounds(x: 1..2)]\nprotected def guarded(x : Int32)\nend\nend"
    schemas = bounds_generator_in(code, "case.cr").schemas
    schemas.keys.should eq(["Crate#shown"])
  end

  it "VIS11: --openapi leaves out a private initialize and keys a public one Type.new" do
    code = "class Open\n@[Bounds(x: 1..2)]\ndef initialize(x : Int32)\nend\nend\nclass Closed\n@[Bounds(x: 1..2)]\nprivate def initialize(x : Int32)\nend\nend"
    bounds_generator_in(code, "case.cr").schemas.keys.should eq(["Open.new"])
  end

  # H03: the structural walk past the written names. A private type that no
  # written name spells out is reached only through the resolved type:
  # `typeof` is typed, never read as written.
  {
    "H03: a private type as a union's later member, reached through typeof"   => "class Alpha\nend\nprivate class Zed\nend\ndef made\nflag = uninitialized Bool\nflag ? Alpha.new : Zed.new\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : typeof(made) = made)\nend",
    "H03: a private type as a generic argument, reached through typeof"       => "private class Zed\nend\ndef made : Array(Zed)\nlist = uninitialized Array(Zed)\nlist\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : typeof(made) = made)\nend",
    "H03: a private type as a later generic argument, reached through typeof" => "class Pair(A, B)\nend\nprivate class Zed\nend\ndef made : Pair(Int32, Zed)\npair = uninitialized Pair(Int32, Zed)\npair\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : typeof(made) = made)\nend",
  }.each do |id, code|
    it "#{id}: refuses before writing" do
      expect_raises(Crystal::BoundsSpecs::Error, "of 'y' in ::pick names Zed, which is private to its file") { bounds_generator_in(code, "case.cr").specs("./case") }
    end
  end

  it "H03: with public types the walk finds nothing private, and the tool refuses for the compiler's reason: no call can pass a typeof restriction" do
    code = "class Alpha\nend\nclass Zed\nend\ndef made\nflag = uninitialized Bool\nflag ? Alpha.new : Zed.new\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : typeof(made) = made)\nend"
    bounds_generator_in(code, "case.cr").specs("./case").should contain("pick(x: 1)")
    # The compiler takes a typeof restriction in a declaration and refuses
    # it in every call, so the check of the written calls stops the write.
    generator = bounds_generator_with_prelude(code)
    generator.specs("./sample").should contain("pick(x: 1)")
    expect_raises(Crystal::BoundsSpecs::Error, "cannot write a spec that passes: the generated call pick(x: 1) does not compile: can't use typeof in type restrictions") do
      generator.check_written_calls
    end
  end
end

describe "case book: other generator cases" do
  it "CT17 (#472): generates specs for a class method on a generic class, called on the type's bare name" do
    generator = bounds_generator("class Box(T)\n@[Bounds(x: 1..2)]\ndef self.read(x : Int32)\nend\nend")
    specs = generator.specs("./sample")
    specs.should contain(%(describe "Box(T).read" do))
    specs.should contain("Box.read(x: 1)")
    specs.should contain("Box.read(x: 2)")
    specs.should contain(%|expect_bounds_diagnostic("Box.read(x: false)"|)
    generator.schemas.keys.should eq(["Box(T).read"])
  end

  it "CT17: refuses a class method on a generic class whose signature names a type parameter, and an instance method" do
    {
      "class Box(T)\n@[Bounds(x: 1..2)]\ndef self.read(x : Int32, item : T)\nend\nend"    => "expected a signature without type parameters for Box(T).read: 'item : T' names one",
      "class Box(T)\n@[Bounds(x: 1..2)]\ndef self.read(x : Int32) : Array(T)\nend\nend"   => "expected a signature without type parameters for Box(T).read: its return type Array(T) names one",
      "class Box(T)\n@[Bounds(x: 1..2)]\ndef self.read(x : Int32, item : self)\nend\nend" => "expected a signature without type parameters for Box(T).read: 'item : self' names one",
      "class Box(T)\n@[Bounds(x: 1..2)]\ndef read(x : Int32)\nend\nend"                   => "expected a concrete receiver for Box(T)#read",
    }.each do |code, message|
      expect_raises(Crystal::BoundsSpecs::Error, message) { bounds_generator(code).specs("./sample") }
    end
  end

  it "OTH01 (#467): calls Type.new at each edge of a bounded initialize and keys its schema Type.new" do
    generator = bounds_generator("class Crate\n@[Bounds(size: 1..2)]\ndef initialize(size : Int32)\nend\nend")
    generator.specs("./sample").should contain("Crate.new(size: 1)")
    generator.schemas.to_json.should contain(%("Crate.new"))
  end

  it "OTH02 (#468): generates specs for a keyword-only method" do
    specs = bounds_generator("@[Bounds(port: 1..2)]\ndef connect(*, port : Int32)\nend").specs("./sample")
    specs.should contain("connect(port: 1)")
    specs.should contain("connect(port: 2)")
    specs.should contain(%|expect_bounds_diagnostic("connect()"|)
  end

  it "OTH02: holds the parameters before and after the bare splat by name, and still refuses a named splat" do
    bounds_generator("@[Bounds(port: 1..2)]\ndef connect(host : String, *, port : Int32, mode : Bool)\nend").specs("./sample").should contain(%(connect(host: "x", port: 1, mode: false)))
    expect_raises(Crystal::BoundsSpecs::Error, "expected a public concrete method with ordinary parameters: ::connect") do
      bounds_generator("@[Bounds(port: 1..2)]\ndef connect(*hosts : String, port : Int32)\nend").specs("./sample")
    end
  end

  it "OTH04 (#470): a float range refuses NaN beside both neighbors" do
    specs = bounds_generator("@[Bounds(x: 0.0..1.0)]\ndef ratio(x : Float64)\nend").specs("./sample")
    specs.should contain("refuses x = #{0.0.prev_float}")
    specs.should contain("refuses x = #{1.0.next_float}")
    specs.should contain(%(expect_raises(::ArgumentError) { ratio(x: Float64::NAN) }.message.should eq("Invalid x")))
  end

  it "OTH05 (#470): an allowed-value list refuses the neighbors of each listed value" do
    specs = bounds_generator("@[Bounds(x: [1, 3])]\ndef level(x : Int32)\nend").specs("./sample")
    specs.should contain("refuses x = 0")
    specs.should contain("refuses x = 2")
    specs.should contain("refuses x = 4")
  end

  it "OTH09 (#477): renders the exception class by its full path" do
    code = %(module MyDomain\nclass ArgumentError < Exception\nend\n@[Bounds(a: {1..2, "bad a"}, b: {1..2, ArgumentError, "bad b"})]\ndef self.pick(a : Int32, b : Int32)\nend\nend)
    doc_bounds(code, "pick").should eq({
      "a" => %(1..2 (non-nil); raises ::ArgumentError: "bad a"),
      "b" => %(1..2 (non-nil); raises ::MyDomain::ArgumentError: "bad b"),
    })
  end
end

# These examples compile with the standard library, as the tool does: the
# generator asks the compiler about every call a generated spec makes.
describe Crystal::BoundsSpecs::Generator do
  describe "#check_written_calls" do
    it "accepts the calls of a spec that will pass" do
      generator = bounds_generator_with_prelude("@[Bounds(x: 1..2)]\ndef scaled(x : Int32, items : Array(String) = [] of String) : Int32\nx\nend")
      generator.specs("./sample").should contain("scaled(x: 1)")
      generator.check_written_calls.should be_nil
    end

    context "at the boundary" do
      it "accepts a bounded initialize, a keyword-only method, a Bytes length and a float range with NaN" do
        generator = bounds_generator_with_prelude(<<-CRYSTAL)
          class Crate
            @[Bounds(size: 1..2)]
            def initialize(size : Int32)
            end

            @[Bounds(port: 1..2, payload: 0..4, ratio: 0.0..1.0)]
            def self.connect(*, port : Int32, payload : Bytes, ratio : Float64) : Nil
            end
          end
          CRYSTAL
        specs = generator.specs("./sample")
        specs.should contain("Crate.new(size: 1)")
        specs.should contain("Crate.connect(port: 1, payload: Bytes.new(0), ratio: 0.0)")
        specs.should contain("ratio: Float64::NAN")
        generator.check_written_calls.should be_nil
      end

      it "accepts nothing to check before any spec was written" do
        bounds_generator("@[Bounds(x: 1..2)]\ndef scaled(x : Int32)\nend").check_written_calls.should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses to write a spec whose calls would not compile" do
        generator = bounds_generator_with_prelude("@[Bounds(x: 1..2)]\ndef broken(x : Int32) : Int32\nx.no_such_method\nend")
        generator.specs("./sample").should contain("broken(x: 1)")
        expect_raises(Crystal::BoundsSpecs::Error, "cannot write a spec that passes: the generated call broken(x: 1) does not compile: undefined method 'no_such_method' for Int32") do
          generator.check_written_calls
        end
      end

      it "refuses to write a probe the compiler refuses for another reason than the one its example expects" do
        # A macro of the method's name takes the call without the argument,
        # so the missing-argument probe would not see the error it expects.
        generator = bounds_generator_with_prelude("macro take\nend\n@[Bounds(x: 1..2)]\ndef take(x : Int32) : Int32\nx\nend")
        generator.specs("./sample").should contain(%[expect_bounds_diagnostic("take()"])
        expect_raises(Crystal::BoundsSpecs::Error, %(cannot write a spec that passes: the compiler refuses take() with "macro 'take' must be defined before this point but is defined later", not with the error a generated example expects)) do
          generator.check_written_calls
        end
      end
    end
  end
end

describe Crystal::BoundsSpecs::Samples do
  describe ".bytes?" do
    it "is true for Slice(UInt8)" do
      program = Program.new
      Crystal::BoundsSpecs::Samples.bytes?(program.slice.instantiate([program.uint8] of Crystal::TypeVar)).should be_true
    end

    context "at the boundary" do
      it "is false for a slice of another element and for an array of UInt8" do
        program = Program.new
        Crystal::BoundsSpecs::Samples.bytes?(program.slice.instantiate([program.int8] of Crystal::TypeVar)).should be_false
        Crystal::BoundsSpecs::Samples.bytes?(program.array_of(program.uint8)).should be_false
      end
    end

    context "just past the boundary" do
      it "is false for a scalar, and a slice of another element gets no fixture" do
        program = Program.new
        Crystal::BoundsSpecs::Samples.bytes?(program.uint8).should be_false
        Crystal::BoundsSpecs::Samples.default(program.slice.instantiate([program.uint8] of Crystal::TypeVar)).should eq("Bytes.new(0)")
        expect_raises(Crystal::BoundsSpecs::Error, "provide a scalar fixture for Slice(Int8)") do
          Crystal::BoundsSpecs::Samples.default(program.slice.instantiate([program.int8] of Crystal::TypeVar))
        end
      end
    end
  end
end

describe Crystal::BoundsSpecs::OutputFolder do
  describe "#check_hard_links" do
    it "accepts a folder whose filesystem has hard links, and leaves nothing behind" do
      with_tempfile("bounds-output-folder") do |directory|
        Dir.mkdir_p(directory)
        Crystal::BoundsSpecs::OutputFolder.new(directory).check_hard_links.should be_nil
        Dir.children(directory).should be_empty
      end
    end

    context "at the boundary" do
      it "leaves the files already in the folder as they are" do
        with_tempfile("bounds-output-folder-kept") do |directory|
          Dir.mkdir_p(directory)
          File.write(File.join(directory, "kept.cr"), "kept")
          Crystal::BoundsSpecs::OutputFolder.new(directory).check_hard_links.should be_nil
          Dir.children(directory).should eq(["kept.cr"])
          File.read(File.join(directory, "kept.cr")).should eq("kept")
        end
      end
    end

    context "just past the boundary" do
      it "raises the file error itself for a folder that does not exist" do
        with_tempfile("bounds-output-folder-missing") do |directory|
          expect_raises(File::NotFoundError) { Crystal::BoundsSpecs::OutputFolder.new(File.join(directory, "missing")).check_hard_links }
        end
      end
    end
  end

  describe "#refusal" do
    it "names the folder and its missing hard links for a link the filesystem does not support" do
      error = File::Error.from_os_error("Error creating link", Errno::EOPNOTSUPP, file: "/Volumes/FAT/.bounds-a.tmp", other: "/Volumes/FAT/.bounds-b.tmp")
      refusal = Crystal::BoundsSpecs::OutputFolder.new("/Volumes/FAT").refusal(error)
      refusal.try(&.message).should eq("/Volumes/FAT does not support hard links, which keep an output from replacing a file; write the outputs to a folder on a filesystem that has them")
    end

    context "at the boundary" do
      it "reads operation not permitted, which Linux reports for FAT, the same way" do
        error = File::Error.from_os_error("Error creating link", Errno::EPERM, file: "/mnt/fat/.bounds-a.tmp", other: "/mnt/fat/.bounds-b.tmp")
        Crystal::BoundsSpecs::OutputFolder.new("/mnt/fat").refusal(error).should be_a(Crystal::BoundsSpecs::Error)
      end
    end

    context "just past the boundary" do
      it "returns nil for any other error, which check_hard_links then raises as it is" do
        error = File::Error.from_os_error("Error creating link", Errno::EACCES, file: "/locked/.bounds-a.tmp", other: "/locked/.bounds-b.tmp")
        Crystal::BoundsSpecs::OutputFolder.new("/locked").refusal(error).should be_nil
        with_tempfile("bounds-output-folder-file") do |path|
          File.write(path, "a file, not a folder")
          expect_raises(File::Error) { Crystal::BoundsSpecs::OutputFolder.new(path).check_hard_links }
        end
      end
    end
  end
end
