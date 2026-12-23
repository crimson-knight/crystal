def convert(a : Float32x4, i : Int32x4)
  back = Float32x4.from_bits(a.to_bits)
  i.to_f32
end

convert(Float32x4.splat(2.0_f32), Int32x4.new(1, 2, 3, 4))
