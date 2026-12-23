require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  enum Side
    Left
  end
end

puts LibBox::Side::Left
