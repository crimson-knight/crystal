require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
def size
  2
end

puts size
