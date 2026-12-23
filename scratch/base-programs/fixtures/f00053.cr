abstract class Foo
  abstract def foo(*, x)
end

class Bar < Foo
  def foo(a = 0, b = 0)
  end
end
