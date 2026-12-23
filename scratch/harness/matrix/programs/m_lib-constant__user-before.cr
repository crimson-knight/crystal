require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  LIMIT = 3
end

puts LibBox::LIMIT
