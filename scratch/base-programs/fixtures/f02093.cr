class Foo
end

def foo(x : Foo.class)
  x.new
end

->foo(Foo.class)
