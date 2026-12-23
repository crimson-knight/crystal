class Foo
end

class Bar < Foo
end

def foo(x : Bar) forall Bar
  true
end

def foo(x : Foo)
  1
end

{foo(Foo.new), foo(Bar.new), foo('a')}
