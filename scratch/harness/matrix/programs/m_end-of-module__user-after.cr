require "json"

module Outer
  @[Mark(1)]
end

module After
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{After.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}

annotation Mark
end
