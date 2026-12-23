def last_lane(a : Float32x4)
  a.swizzle(3, 0, 3, 0)
end

last_lane(Float32x4.splat(1.0_f32))
