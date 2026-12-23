def foo(x, y, z)
  x &- y &* z
end

tup = {y: 20, z: 30}
foo 1000, **tup
