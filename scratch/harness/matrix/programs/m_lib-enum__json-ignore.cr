require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  enum Side
    Left
  end
end

puts LibBox::Side::Left
