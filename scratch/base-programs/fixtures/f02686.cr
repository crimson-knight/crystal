class Foo
  def foo(x); end
end

abstract class Bar < Foo
  abstract def foo(y)
end

abstract class Baz < Bar
end
