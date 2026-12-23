require "json"
annotation Mark
end

value = 1.as(typeof(begin
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  x = 1
  x
end))
puts value
