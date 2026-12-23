abstract class Foo
  abstract def foo(x)
end

class Bar < Foo
  def foo(x : Int32)
  end
end
