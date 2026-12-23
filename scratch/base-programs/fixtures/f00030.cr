abstract class Foo
  abstract def foo(x : NoReturn)
end

class Bar < Foo
  def foo(x : Int32)
  end
end
