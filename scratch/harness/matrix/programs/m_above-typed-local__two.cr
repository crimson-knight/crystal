require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
value : Array(Int32) = [1]
puts value
