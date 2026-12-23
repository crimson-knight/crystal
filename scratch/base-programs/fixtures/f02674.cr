abstract class Foo
  abstract def foo(a b)
end

class Bar < Foo
  def foo(a c); end
end
