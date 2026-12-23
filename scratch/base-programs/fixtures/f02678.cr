abstract class Foo
  abstract def foo(x : Int32)
end

class Bar < Foo
  def foo(y : Int32 | Char); end
  def foo(z : Int32 | String); end
end
