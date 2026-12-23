require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  enum Side
    Left
  end
end

puts LibBox::Side::Left
