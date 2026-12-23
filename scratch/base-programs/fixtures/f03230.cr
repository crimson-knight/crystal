def foo(x = 1, y = 2, z = 3)
  x &+ y &+ z
end

foo &+ foo(9) &+ foo(3, 4) &+ foo(6, 3, 1)
