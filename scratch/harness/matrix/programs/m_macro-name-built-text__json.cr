require "json"
annotation Mark
end

def go
  {% begin %}
    @[{{ "JSON::Field(key: \"renamed\")".id }}]
    value = 1
  {% end %}
  2
end

puts go
