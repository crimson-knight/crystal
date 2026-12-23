def foo(x, y, z)
  x &- y &* z
end

tup = {z: 30}
foo **tup, x: 1000, y: 20
