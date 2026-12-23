require "json"
annotation Mark
end

def go
  @[JSON::Field(key: "renamed")]
  value = 1
end

puts 2
