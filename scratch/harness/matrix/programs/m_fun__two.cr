require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
fun matrix_size : Int32
  2
end

puts matrix_size
