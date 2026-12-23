class Foo(T)
end

def foo
  Foo(typeof(foo)).new
end

foo
