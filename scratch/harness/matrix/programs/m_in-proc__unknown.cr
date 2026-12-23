require "json"
annotation Mark
end

work = ->(x : Int32) do
  @[NoSuchName]
  y = x
  y
end
puts work.call(2)
