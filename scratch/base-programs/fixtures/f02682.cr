abstract class Foo
  abstract def foo(x : Int32, *, y : Int32, z : Int32)
end

class Bar < Foo
  def foo(x : Int32, *, z : Int32, y : Int32); end
  def foo(w : Int, *, y : Int32, z : Int32); end
end
