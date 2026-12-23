require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
macro make
  1
end

puts make
