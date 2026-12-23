require "json"
annotation Mark
end

@[Mark(1)]
macro make
  1
end

puts make
