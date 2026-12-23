require "json"
annotation Mark
end

abstract class Shape
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  abstract def size : Int32
end

class Dot < Shape
  def size : Int32
    0
  end
end

puts Dot.new.size
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Shape.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
