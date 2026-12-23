require "json"

value = 1.as(typeof(begin
  @[Mark(1)]
  x = 1
  x
end))
puts value

annotation Mark
end
