require "json"
annotation Mark
end

def go
  @[JSON::Field(ignore: true)]
  value = 1
  value
end

puts go
