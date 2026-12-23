abstract class Foo
  abstract def foo(*, x)
end

class Bar < Foo
  def foo(*, x, y = 1)
  end
end
