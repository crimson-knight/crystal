abstract class Foo
  abstract def foo(*args)
end

class Bar < Foo
  def foo(a = 1, *args)
  end
end
