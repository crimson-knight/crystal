require "json"
annotation Mark
end

[1].each do
  @[JSON::Field(key: "renamed")]
  value = 1
end
puts 2
