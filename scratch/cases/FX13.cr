HUGE = 1e400
@[Bounds(x: 0.0..1.0)]
def unit(x : Float64 = HUGE) : Float64
  raise ArgumentError.new("Invalid x") unless 0.0 <= x <= 1.0
  x
end
