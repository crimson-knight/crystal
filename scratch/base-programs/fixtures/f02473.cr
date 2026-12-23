class Foo(T)
end

def foo(type, *args)
  foo 1, Foo(typeof(args)).new
end

foo "foo", 1
