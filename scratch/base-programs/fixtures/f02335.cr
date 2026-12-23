class Foo(*T)
end

def method(x : Foo(A, *B, *C)) forall A, B, C
  {A, B, C}
end

foo = Foo(Int32, Char, String, Bool).new
method(foo)
