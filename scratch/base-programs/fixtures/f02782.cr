:four

enum Foo
  One
  Two
  Three
end

def foo(x : Foo)
  x
end

foo(:three)
