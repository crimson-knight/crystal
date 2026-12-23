@[Bounds(x: 1..5, y: 0..9)]
def read(x : LibC::Int, y : LibC::SizeT)
  x
end
puts read(1, 2_u64)
