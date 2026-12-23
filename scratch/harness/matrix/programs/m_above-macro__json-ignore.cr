require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
macro make
  1
end

puts make
