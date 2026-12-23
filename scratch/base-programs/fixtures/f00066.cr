abstract class Foo
  abstract def foo(**kargs)
end

class Bar < Foo
  def foo(**kargs)
  end
end
