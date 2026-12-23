require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(ignore: true)]
  getter(cache) { 5 }
  getter a : Int32 = 1
  def initialize
  end
end
row = Row.from_json(%({"a":2,"cache":9}))
p row.cache
puts row.to_json
