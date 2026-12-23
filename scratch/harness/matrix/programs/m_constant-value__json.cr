require "json"
annotation Mark
end

LIMIT = begin
  @[JSON::Field(key: "renamed")]
  value = 1
  value
end

puts LIMIT
