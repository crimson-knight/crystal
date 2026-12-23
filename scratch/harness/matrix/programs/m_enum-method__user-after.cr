require "json"

enum Side
  Left
  Right

  @[Mark(1)]
  def other
    Left
  end
end

puts Side::Right.other
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Side.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}

annotation Mark
end
