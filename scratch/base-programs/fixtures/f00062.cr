abstract class Foo
  abstract def foo(*args)
end

class Bar < Foo
  def foo(*args)
  end
end
