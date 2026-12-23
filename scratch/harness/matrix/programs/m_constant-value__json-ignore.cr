require "json"
annotation Mark
end

LIMIT = begin
  @[JSON::Field(ignore: true)]
  value = 1
  value
end

puts LIMIT
