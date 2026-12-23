require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
annotation Note
end
{% for ann in [JSON::Field, Deprecated, Mark] %}
  puts "{{ann}} {{Note.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
{% end %}
