require "json"
annotation Mark
end

module Outer
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
end

module After
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{After.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
