def foo(x, *, y)
  1
end

def foo(x, *, z)
  'a'
end

a = foo(1, y: 2)
b = foo(1, z: 2)

{a, b}
