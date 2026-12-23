require "json"

work = ->(x : Int32) do
  @[Mark(1)]
  y = x
  y
end
puts work.call(2)

annotation Mark
end
