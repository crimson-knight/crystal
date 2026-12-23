class Foo(T)
end

def bar(a : Foo)
  1
end

def bar(a : Foo(Int32))
  true
end

{
  bar(Foo(Int32).new),
  bar(Foo(Float64).new)
}
