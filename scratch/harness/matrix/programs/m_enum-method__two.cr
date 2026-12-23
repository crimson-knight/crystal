require "json"
annotation Mark
end

enum Side
  Left
  Right

  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  def other
    Left
  end
end

puts Side::Right.other
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Side.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
