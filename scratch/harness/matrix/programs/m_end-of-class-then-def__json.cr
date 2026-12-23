require "json"
annotation Mark
end

class Outer
  @[JSON::Field(key: "renamed")]
end

def after
  2
end

puts after
