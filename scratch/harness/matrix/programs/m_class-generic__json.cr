require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
class Crate(T)
  @[JSON::Field(key: "renamed")]
  getter size = 1
end

puts Crate(Int32).new.size
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Crate.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
