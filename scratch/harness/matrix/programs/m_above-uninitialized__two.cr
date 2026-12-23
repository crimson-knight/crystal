require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
value = uninitialized Int32
value = 1
puts value
