abstract class Foo
  abstract def foo(x : Int32, y : Int32)
end

class Bar < Foo
  def foo(x : Int32 | Char, y : Int); end
  def foo(y : Int32 | String, z : Int32); end
end
