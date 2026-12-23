def foo
  tup = {1, 2, 3}
  yield *tup
end

foo do |x, y, z|
  x &+ y &+ z
end
