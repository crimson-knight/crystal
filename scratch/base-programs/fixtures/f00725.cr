class Foo
end

class Bar < Foo
end

def foo(x : Foo.class)
  1
end

def foo(x : Bar.class)
  'a'
end

{foo(Bar), foo(Foo)}
