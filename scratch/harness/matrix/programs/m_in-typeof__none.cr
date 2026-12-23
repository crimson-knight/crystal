require "json"
annotation Mark
end

value = 1.as(typeof(begin
  x = 1
  x
end))
puts value
