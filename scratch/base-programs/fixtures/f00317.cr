def foo(&block : {Float64, Int32} -> _)
  tup = {1.0, 3}
  block.call tup
end

foo do |x, y|
  z = x < y
  {x, y, z}
end
