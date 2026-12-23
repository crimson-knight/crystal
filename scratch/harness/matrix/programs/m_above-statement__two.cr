require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
puts 1
