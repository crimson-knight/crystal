require "json"
annotation Mark
end

module Shelf
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Shelf.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
