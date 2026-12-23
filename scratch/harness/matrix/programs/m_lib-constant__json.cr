require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  LIMIT = 3
end

puts LibBox::LIMIT
