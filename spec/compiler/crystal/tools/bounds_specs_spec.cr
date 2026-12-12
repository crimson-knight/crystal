require "../../../spec_helper"

private def bounds_generator(code : String)
  program = top_level_semantic(code).program
  Crystal::BoundsSpecs::Generator.new(program, program.list_of_bounded_methods)
end

describe Crystal::BoundsSpecs::Generator do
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
    specs.should contain("expect_raises(ArgumentError) { twice(count: 0) }")
    specs.should contain("expect_raises(ArgumentError) { twice(count: 4) }")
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
end
