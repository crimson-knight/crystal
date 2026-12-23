require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  alias Size = Int32
end

puts LibBox::Size.new(1)
