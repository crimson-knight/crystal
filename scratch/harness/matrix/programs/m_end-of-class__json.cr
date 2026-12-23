require "json"
annotation Mark
end

class Outer
  @[JSON::Field(key: "renamed")]
end

class After
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{After.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
