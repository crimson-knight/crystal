require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
value = 1
puts value
