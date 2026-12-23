require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
value = 1
puts value
