require "json"
annotation Mark
end

enum Side
  Left
  @[JSON::Field(key: "renamed")]
  Right
end

puts Side::Right
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Side.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
