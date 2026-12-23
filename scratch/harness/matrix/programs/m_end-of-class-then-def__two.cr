require "json"
annotation Mark
end

class Outer
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
end

def after
  2
end

puts after
