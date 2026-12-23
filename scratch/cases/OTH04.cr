@[Bounds(x: 0.0..1.0)]
def ratio(x : Float64)
  raise ArgumentError.new("Invalid x") if x < 0.0 || x > 1.0
  x
end
