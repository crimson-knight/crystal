abstract class Foo
  abstract def foo(*, x : Int32, y : String)
end

class Bar < Foo
  def foo(*, y : String, x : Int32)
  end
end
