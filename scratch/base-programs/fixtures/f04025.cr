def pick(flag : Bool) : Float32x4 | Nil
  flag ? Float32x4.splat(1.0_f32) : nil
end

pick(true)
