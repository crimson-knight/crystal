a = Float32x4.splat(2.0_f32)
b = Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32)
c = -(a + b - a * b / a)
i = Int32x4.new(1, 2, 3, 4)
j = ~(i &+ i) & i
