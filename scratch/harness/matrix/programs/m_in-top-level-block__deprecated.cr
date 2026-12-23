require "json"
annotation Mark
end

[1].each do
  @[Deprecated("use other")]
  value = 1
end
puts 2
