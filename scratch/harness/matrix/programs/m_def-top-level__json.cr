require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
def size
  2
end

puts size
