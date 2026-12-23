class Foo(T)
end

def foo
  1 || Foo(typeof(foo)).new
end

foo
