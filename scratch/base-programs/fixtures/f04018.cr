def turn(a : Float32x4)
  a.swizzle(index0: 3, index1: 0, index2: 3, index3: 0)
end

turn(Float32x4.splat(1.0_f32))
