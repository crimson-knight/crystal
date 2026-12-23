require "json"

lib LibBox
  @[Mark(1)]
  alias Size = Int32
end

puts LibBox::Size.new(1)

annotation Mark
end
