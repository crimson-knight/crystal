X = 1

class Foo(N)
end

def foo(a : Foo(X))
  'a'
end

def foo(a : Foo(1))
  true
end

foo(Foo(1).new)
