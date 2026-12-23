class Foo(T)
end

class Bar(U)
end

def bar(a : Bar(Int32))
  true
end

def bar(a : Foo)
  1
end

{
  bar(Foo(Int32).new),
  bar(Bar(Int32).new)
}
