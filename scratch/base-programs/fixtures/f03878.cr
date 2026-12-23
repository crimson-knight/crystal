def foo(z)
  z &+ 1
end

def foo(z)
  ->(x : Int32) { x &+ previous_def }
end

x = foo(2)
x.call(3)
