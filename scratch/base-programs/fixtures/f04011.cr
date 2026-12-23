def rearrange(a : Float32x4, b : Float32x4)
  a.shuffle_lanes(b, 0, 4, 1, 5).swizzle(3, 2, 1, 0)
end

rearrange(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
