class Foo
end

def foo(x : Foo)
  true
end

def foo(x : _)
  'a'
end

foo(Foo.new)
