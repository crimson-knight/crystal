require "json"
annotation Mark
end

class Outer
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
end

class After
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{After.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
