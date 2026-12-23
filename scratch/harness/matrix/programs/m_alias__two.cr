require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
alias Size = Int32

puts Size.new(3)
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Size.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
