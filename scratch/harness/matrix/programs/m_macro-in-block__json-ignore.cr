require "json"
annotation Mark
end

macro mark_it
  @[JSON::Field(ignore: true)]
  value = 1
end

def go
  [1].each { mark_it }
  2
end

puts go
