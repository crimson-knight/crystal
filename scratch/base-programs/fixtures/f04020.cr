def mix(a : Float32x4, b : Float32x4)
  a.shuffle_lanes(b, 7, 1, 2, index3: 4)
end

mix(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
