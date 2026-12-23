require "json"
annotation Mark
end

value = 1.as(typeof(begin
  @[Deprecated("use other")]
  x = 1
  x
end))
puts value
