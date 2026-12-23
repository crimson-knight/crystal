abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo
    yield
  end
end
