require "json"
annotation Mark
end

class Outer
  @[JSON::Field(ignore: true)]
end

def after
  2
end

puts after
