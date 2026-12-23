require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
def size
  2
end

puts size
