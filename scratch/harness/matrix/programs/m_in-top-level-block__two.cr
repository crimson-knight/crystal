require "json"
annotation Mark
end

[1].each do
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end
puts 2
