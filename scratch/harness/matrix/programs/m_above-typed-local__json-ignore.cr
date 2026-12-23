require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
value : Array(Int32) = [1]
puts value
