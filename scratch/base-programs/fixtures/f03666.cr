require "primitives"

def foo(x, z = 10, line = __LINE__)
  z &+ line
end

foo 1, 20
