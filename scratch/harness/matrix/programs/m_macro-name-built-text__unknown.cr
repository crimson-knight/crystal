require "json"
annotation Mark
end

def go
  {% begin %}
    @[{{ "NoSuchName".id }}]
    value = 1
  {% end %}
  2
end

puts go
