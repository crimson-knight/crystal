a = Float32x4.splat(2.0_f32)
b = a.abs.sqrt.fma(a, a)
i = Int32x4.new(1, 2, 3, 4)
j = i.min(i)
