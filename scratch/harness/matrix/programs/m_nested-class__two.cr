require "json"
annotation Mark
end

class Outer
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  class Inner
  end
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Outer::Inner.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
