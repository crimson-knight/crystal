require "json"
annotation Mark
end

def go
  @[JSON::Field(key: "renamed")]
  value = 1
  value
end

puts go
