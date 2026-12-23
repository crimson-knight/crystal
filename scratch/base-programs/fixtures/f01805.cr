module Foo
end

class Gen(T)
end

def foo(x : Gen(Foo))
  1
end

foo(Gen(Foo).new)
