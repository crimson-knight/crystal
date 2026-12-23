abstract class Foo
  abstract def foo(*, foo = 1)
end

class Bar < Foo
  def foo(*, foo = 2)
  end
end
