class Foo(T)
end

class Mod::Foo(G)
end

def bar(a : Foo(Int32))
  true
end

def bar(a : Mod::Foo)
  1
end

{
  bar(Foo(Int32).new),
  bar(Mod::Foo(Int32).new)
}
