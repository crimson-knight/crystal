require "nil"

def foo
  1 &+ yield
end

foo { break 2 }.to_i!
