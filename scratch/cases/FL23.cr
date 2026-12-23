@[Bounds(x: 0e9223372036854775807..1.0)]
def ratio(x : Float64)
  raise ArgumentError.new("Invalid x") unless 0.0 <= x <= 1.0
  x
end
