require "json"
annotation Mark
end

macro mark_it
  @[Mark(1)]
  value = 1
end

def go
  mark_it
end

puts 2
