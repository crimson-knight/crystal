abstract class Foo
  abstract def foo(x = 1)
end

class Bar < Foo
  def foo(x)
  end
end
