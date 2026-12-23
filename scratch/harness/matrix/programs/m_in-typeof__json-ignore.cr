require "json"
annotation Mark
end

value = 1.as(typeof(begin
  @[JSON::Field(ignore: true)]
  x = 1
  x
end))
puts value
