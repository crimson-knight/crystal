require "json"
annotation Mark
end

value = 1.as(typeof(begin
  @[NoSuchName]
  x = 1
  x
end))
puts value
