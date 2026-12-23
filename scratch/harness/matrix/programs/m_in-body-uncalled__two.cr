require "json"
annotation Mark
end

def go
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end

puts 2
