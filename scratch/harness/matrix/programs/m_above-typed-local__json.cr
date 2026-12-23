require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
value : Array(Int32) = [1]
puts value
