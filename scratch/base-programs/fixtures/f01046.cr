class Gen(T)
end

class Sub < Gen(String)
end

def foo(x : Gen(String))
  1
end

foo(Gen(String).new.as(Gen(String)))
