require "json"
struct Point
  include JSON::Serializable
  @[JSON::Field(key: "horizontal")]
  getter x : Int32
  @[JSON::Field(ignore: true)]
  property note : String?
  @[JSON::Field(emit_null: true)]
  getter y : Float64?
  def initialize(@x, @y = nil)
  end
end
puts Point.from_json(%({"horizontal": 4, "y": 2.5})).to_json
puts Point.new(3).to_json
