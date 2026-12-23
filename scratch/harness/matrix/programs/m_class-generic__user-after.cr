require "json"

@[Mark(1)]
class Crate(T)
  @[Mark(1)]
  getter size = 1
end

puts Crate(Int32).new.size
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Crate.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}

annotation Mark
end
