require "json"
annotation Mark
end

LIMIT = begin
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
  value
end

puts LIMIT
