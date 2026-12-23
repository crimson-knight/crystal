require "json"
class Row
  include JSON::Serializable
  @[JSON::Field(ignore: true)]
  def cache
    @cache ||= 5
  end
  getter a : Int32 = 1
  def initialize
  end
end
row = Row.new
row.cache
puts row.to_json
