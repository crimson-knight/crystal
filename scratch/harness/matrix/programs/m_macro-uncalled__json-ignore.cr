require "json"
annotation Mark
end

macro mark_it
  @[JSON::Field(ignore: true)]
  value = 1
end

def go
  mark_it
end

puts 2
