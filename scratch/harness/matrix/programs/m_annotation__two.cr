require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
annotation Note
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Note.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
