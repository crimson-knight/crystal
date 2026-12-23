def mix(a : Int32x4, b : Int32x4)
  a.shuffle_lanes(b, 0, 7, 0, 7)
end

mix(Int32x4.new(1, 2, 3, 4), Int32x4.new(5, 6, 7, 8))
