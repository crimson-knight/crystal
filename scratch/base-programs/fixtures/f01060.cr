class Gen(T)
end

alias G = Gen(String | Int32)

def foo(x : G)
  x
end

foo(Gen(Int32).new)
