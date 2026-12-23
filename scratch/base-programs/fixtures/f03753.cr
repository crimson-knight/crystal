def foo(x, *, z : Int32)
  x &+ z
end

def foo(x, *, z : Float64)
  x &* z.to_i!
end

a = foo(10, z: 20)
b = foo(30, z: 40.0)
a &+ b
