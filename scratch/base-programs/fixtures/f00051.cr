abstract class Foo
  abstract def foo(x = 1)
end

class Bar < Foo
  def foo(x = 2)
  end
end
