abstract class Foo
  abstract def foo(x, y : Int32)
end

class Bar < Foo
  def foo(x, y : Float64)
  end
end
