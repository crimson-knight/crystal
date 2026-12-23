def foo(x, y = 2, z = 3)
  x &+ y &+ z
end

foo 1, z: 10
