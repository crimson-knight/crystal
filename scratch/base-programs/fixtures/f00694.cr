def foo(x : T, y : T) forall T
  1
end

class Foo
end

class Bar < Foo
end

x = Foo.new || Bar.new
foo(x, x)
