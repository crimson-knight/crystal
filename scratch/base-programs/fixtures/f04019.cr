def turn(a : Float32x4)
  a.swizzle(index3: 0, index1: 0, index0: 3, index2: 3)
end

turn(Float32x4.splat(1.0_f32))
