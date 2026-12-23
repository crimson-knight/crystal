require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  LIMIT = 3
end

puts LibBox::LIMIT
