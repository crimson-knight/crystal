def turn(a : Int32x4)
  a.swizzle(0, 3, 3, 0)
end

turn(Int32x4.new(1, 2, 3, 4))
