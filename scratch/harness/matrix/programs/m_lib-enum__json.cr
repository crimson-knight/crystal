require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  enum Side
    Left
  end
end

puts LibBox::Side::Left
