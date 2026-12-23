require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(ignore: true)]
  getter cache : Int32 { 5 }
  getter a : Int32 = 1
  def initialize
  end
end
row = Row.new
row.cache
puts row.to_json
