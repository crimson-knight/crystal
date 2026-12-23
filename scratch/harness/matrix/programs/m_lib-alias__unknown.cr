require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  alias Size = Int32
end

puts LibBox::Size.new(1)
