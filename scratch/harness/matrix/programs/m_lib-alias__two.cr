require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  alias Size = Int32
end

puts LibBox::Size.new(1)
