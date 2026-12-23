require "json"

class Row
  include JSON::Serializable
  @[Wire(key: "y")]
  getter x : Int32 = 1

  def initialize
  end
end

alias Wire = JSON::Field
puts Row.new.to_json
