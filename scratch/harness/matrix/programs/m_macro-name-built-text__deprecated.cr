require "json"
annotation Mark
end

def go
  {% begin %}
    @[{{ "Deprecated(\"use other\")".id }}]
    value = 1
  {% end %}
  2
end

puts go
