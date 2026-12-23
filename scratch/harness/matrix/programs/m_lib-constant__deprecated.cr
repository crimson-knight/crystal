require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  LIMIT = 3
end

puts LibBox::LIMIT
