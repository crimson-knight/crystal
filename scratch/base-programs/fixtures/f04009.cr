def limit(a : Float32x4, b : Float32x4)
  a.min(b).max(b)
end

limit(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
