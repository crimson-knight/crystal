abstract class Foo
  abstract def foo(*args)
end

class Bar < Foo
  def foo(x = 1)
  end
end
