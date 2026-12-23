require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
value = uninitialized Int32
value = 1
puts value
