require "primitives"

def foo(x, line = __LINE__, z = 1)
  z &+ line
end

foo 1, z: 20
