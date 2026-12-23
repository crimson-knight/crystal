require "yaml"
class Row
  include YAML::Serializable
  @[YAML::Field(ignore: true)]
  getter(cache) { 5 }
  getter a : Int32 = 1
  def initialize
  end
end
row = Row.new
row.cache
p row.to_yaml
