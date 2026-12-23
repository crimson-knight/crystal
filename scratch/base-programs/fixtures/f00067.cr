abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo(**kargs)
  end
end
