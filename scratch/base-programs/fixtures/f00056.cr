abstract class Foo
  abstract def foo(*, x : Int32)
end

class Bar < Foo
  def foo(*, x : String)
  end
end
