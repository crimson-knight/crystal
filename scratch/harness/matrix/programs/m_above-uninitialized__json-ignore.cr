require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
value = uninitialized Int32
value = 1
puts value
