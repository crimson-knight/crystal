class Row
  @[JSON::Field(key: "y")]
  getter x : Int32 = 1
end
require "json"
class Row
  include JSON::Serializable
  def initialize
  end
end
puts Row.new.to_json
