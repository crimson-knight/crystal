class Foo(A)
end

def foo(a : Foo(P)) : Foo(P) forall P
  a
end

foo(Foo(1).new)
