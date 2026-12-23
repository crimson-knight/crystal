class Row
  @[Bounds(returns: 1..5)]
  getter size : Int32 = 2
end
puts Row.new.size
