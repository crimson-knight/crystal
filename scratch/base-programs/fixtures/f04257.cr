require "prelude"

def foo
  with -1 yield
end

def plus_two(x)
  x + 2
end

foo do
  plus_two abs
end
