require "json"
annotation Mark
end

LIMIT = begin
  @[Mark(1)]
  value = 1
  value
end

puts LIMIT
