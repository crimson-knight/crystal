class Foo(T)
end

def foo(x : T) forall T
  Foo(T).new
end

foo 1
