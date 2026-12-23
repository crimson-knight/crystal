require "json"
annotation Mark
end

def go
  {% begin %}
    @[{{ "Mark(1)".id }}]
    value = 1
  {% end %}
  2
end

puts go
