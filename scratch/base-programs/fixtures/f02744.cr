class Foo(T)
end

alias FooString = Foo(String)

def take(foo : Foo(String))
  1
end

def take(foo : FooString)
  2
end

take(Foo(String).new)
