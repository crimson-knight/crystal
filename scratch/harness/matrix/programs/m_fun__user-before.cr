require "json"
annotation Mark
end

@[Mark(1)]
fun matrix_size : Int32
  2
end

puts matrix_size
