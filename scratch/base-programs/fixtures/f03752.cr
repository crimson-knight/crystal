def foo(x, *, y)
  x &+ y
end

def foo(x, *, z)
  x &* z
end

a = foo(10, y: 20)
b = foo(30, z: 40)
a &+ b
