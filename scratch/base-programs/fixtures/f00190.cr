enum Foo
  One
  Two
  Three
end

enum Foo2
  One
  Two
  Three
end

def foo(x : Foo)
  x
end

def foo(x : Foo2)
  x
end

foo(:one)
