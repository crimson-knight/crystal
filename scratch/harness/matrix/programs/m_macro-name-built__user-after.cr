require "json"

macro mark_it(name)
  @[{{name}}]
  value = 1
end

def go
  mark_it(Mark(1))
  2
end

puts go

annotation Mark
end
