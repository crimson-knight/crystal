require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  LIMIT = 3
end

puts LibBox::LIMIT
