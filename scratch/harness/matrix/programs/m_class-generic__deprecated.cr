require "json"
annotation Mark
end

@[Deprecated("use other")]
class Crate(T)
  @[Deprecated("use other")]
  getter size = 1
end

puts Crate(Int32).new.size
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Crate.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
