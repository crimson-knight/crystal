require "json"
annotation Mark
end

macro mark_it
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end

def go
  [1].each { mark_it }
  2
end

puts go
