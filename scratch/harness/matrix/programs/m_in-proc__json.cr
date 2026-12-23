require "json"
annotation Mark
end

work = ->(x : Int32) do
  @[JSON::Field(key: "renamed")]
  y = x
  y
end
puts work.call(2)
