require "json"

macro mark_it
  @[Mark(1)]
  value = 1
end

def go
  [1].each { mark_it }
  2
end

puts go

annotation Mark
end
