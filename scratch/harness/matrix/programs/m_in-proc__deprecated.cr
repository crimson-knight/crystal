require "json"
annotation Mark
end

work = ->(x : Int32) do
  @[Deprecated("use other")]
  y = x
  y
end
puts work.call(2)
