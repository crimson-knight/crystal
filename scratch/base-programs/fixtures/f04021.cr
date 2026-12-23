def mix(a : Int32x4, b : Int32x4)
  a.shuffle_lanes(index2: 2, other: b, index0: 7, index3: 4, index1: 1)
end

mix(Int32x4.new(1, 2, 3, 4), Int32x4.new(5, 6, 7, 8))
