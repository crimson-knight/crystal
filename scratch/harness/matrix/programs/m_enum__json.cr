require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
enum Side
  Left
  Right
end

puts Side::Right
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Side.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
