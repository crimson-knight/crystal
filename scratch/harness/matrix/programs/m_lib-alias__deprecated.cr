require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  alias Size = Int32
end

puts LibBox::Size.new(1)
