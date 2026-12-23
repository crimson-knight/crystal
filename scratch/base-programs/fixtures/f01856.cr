def foo(x, *, z : Int32)
  1
end

def foo(x, *, z : Float64)
  'a'
end

a = foo(1, z: 1)
b = foo(1, z: 1.5)

{a, b}
