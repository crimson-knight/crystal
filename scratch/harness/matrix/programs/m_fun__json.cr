require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
fun matrix_size : Int32
  2
end

puts matrix_size
