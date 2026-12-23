require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(key: "y")]
  def fill
    @x = 5
  end
  def initialize
  end
end
r = Row.new
r.fill
puts r.to_json
