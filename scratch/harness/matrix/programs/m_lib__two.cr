require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
lib LibBox
end

puts 1
