X = 1

class Foo(N)
end

def foo(a : Foo(1))
  'a'
end

def foo(a : Foo(X))
  true
end

foo(Foo(1).new)
