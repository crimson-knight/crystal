require "json"

class Outer
  @[Mark(1)]
  class Inner
  end
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Outer::Inner.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}

annotation Mark
end
