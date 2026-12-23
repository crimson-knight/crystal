require "json"

lib LibBox
  @[Mark(1)]
  enum Side
    Left
  end
end

puts LibBox::Side::Left

annotation Mark
end
