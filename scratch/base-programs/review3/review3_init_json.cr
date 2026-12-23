require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(ignore: true)]
  def initialize(@x : Int32)
  end
end
puts Row.new(1).to_json
