require "prelude"
def foo(x : Array(T), y : T) forall T
  1
end

def foo(x, y)
  1.5
end

foo([1], 1)
