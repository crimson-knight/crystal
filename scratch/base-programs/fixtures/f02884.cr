def foo
  tup = {1, 2, 4}
  yield tup
end

foo do |x, y, z|
  (x &+ y) &* z
end
