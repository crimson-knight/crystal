require "primitives"

def foo; with 1 yield; end

foo do
  to_i64
end
