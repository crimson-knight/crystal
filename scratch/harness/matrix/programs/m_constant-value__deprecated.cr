require "json"
annotation Mark
end

LIMIT = begin
  @[Deprecated("use other")]
  value = 1
  value
end

puts LIMIT
