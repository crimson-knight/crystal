abstract class Foo
  abstract def foo(a)
end

class Bar < Foo
  def foo(a b); end
end
