require "prelude"
def foo(x : Array(T), y : T)
  1
end

def foo(x : Array(Int), y : Int)
  1.5
end

foo([1], 1)
