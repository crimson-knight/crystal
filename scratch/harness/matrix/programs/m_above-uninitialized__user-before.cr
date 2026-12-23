require "json"
annotation Mark
end

@[Mark(1)]
value = uninitialized Int32
value = 1
puts value
