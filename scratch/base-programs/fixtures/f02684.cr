abstract class Foo
  abstract def foo(x : Int32)
end

class Bar < Foo
  def foo(x : Int32, *y); end
  def foo(y : Int32 | String); end
end
