require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
module Shelf
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Shelf.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
