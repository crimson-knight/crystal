require "json"
annotation Mark
end

@[Deprecated("use other")]
record Point, x : Int32

puts Point.new(1)
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Point.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
