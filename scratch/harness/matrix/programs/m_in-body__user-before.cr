require "json"
annotation Mark
end

def go
  @[Mark(1)]
  value = 1
  value
end

puts go
