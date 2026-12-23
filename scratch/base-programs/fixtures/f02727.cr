require "primitives"

def foo; with 1 yield 1.5; end

foo do |f|
  to_i64 + f
end
