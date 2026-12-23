def foo(x, y, z)
  x &- y &* z
end

tup = {x: 1000, z: 30}
foo **tup, y: 20
