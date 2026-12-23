require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
macro make
  1
end

puts make
