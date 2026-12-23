class Foo(*T)
end

def method(x : Foo(Tuple(Int32, String)))
  'a'
end

foo = Foo(Int32, String).new
method(foo)
