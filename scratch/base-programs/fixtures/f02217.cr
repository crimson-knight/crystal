class Foo(T); end

X = 1

def foo(x : Foo(X)) forall X
  true
end

def foo(x : Foo(X))
  'a'
end

{foo(Foo(1).new), foo(Foo(2).new)}
