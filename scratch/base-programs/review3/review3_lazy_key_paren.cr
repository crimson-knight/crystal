require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(key: "other")]
  property(cache) { "five" }
  getter a : Int32 = 1
  def initialize
  end
end
row = Row.new
row.cache
puts row.to_json
