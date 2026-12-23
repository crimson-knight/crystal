def foo(x, y, z, w)
  (x &- y &* z) &* w
end

tup1 = {x: 1000, z: 30}
tup2 = {y: 20, w: 40}
foo **tup2, **tup1
