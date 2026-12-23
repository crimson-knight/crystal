def foo
  yield 1, 2, 3, 4, 5, 6
end

foo do |x, y, *z, w|
  ((((x &+ y) &* z[0]) &- z[1]) &* z[2]) &- w
end
