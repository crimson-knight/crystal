lib A
  alias B = Int32
end

alias C = A::B

def foo(x : C)
  1
end

x = uninitialized C
foo x
