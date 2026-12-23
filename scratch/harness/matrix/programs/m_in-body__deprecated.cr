require "json"
annotation Mark
end

def go
  @[Deprecated("use other")]
  value = 1
  value
end

puts go
