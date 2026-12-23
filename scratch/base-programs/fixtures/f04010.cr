def compare(a : Float32x4, b : Float32x4, i : Int32x4, j : Int32x4)
  mask = a.lanes_less_than(b)
  other = a.lanes_not_equal(b)
  greater = i.lanes_greater_than(j)
  mask.select_lanes(a, b)
end

compare(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32), Int32x4.new(1, 2, 3, 4), Int32x4.new(4, 3, 2, 1))
