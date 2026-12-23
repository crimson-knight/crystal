require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  enum Side
    Left
  end
end

puts LibBox::Side::Left
