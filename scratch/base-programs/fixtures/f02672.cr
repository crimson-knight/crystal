abstract class Foo
  abstract def foo(a b)
end

class Bar < Foo
  def foo(b); end
end
