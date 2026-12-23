require "json"

macro mark_it(name = 1)
  @[{{ "Mark(1)".id }}]
  value = 1
end

private def mark_it(name)
  name + 1
end

private def go
  mark_it(1)
end

puts go

annotation Mark
end
