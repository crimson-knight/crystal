class Foo(T)
end

alias FooString = Foo(String)

def take(foo : FooString)
  2
end

def take(foo : Foo(String))
  1
end

take(Foo(String).new)
