abstract class Foo
  abstract def foo(a, b, c, d)
end

class Bar < Foo
  def foo(a, b, e, d); end
end
