def last_lane(a : Float32x4, b : Float32x4)
  a.shuffle_lanes(b, 7, 0, 0, 0)
end

last_lane(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
