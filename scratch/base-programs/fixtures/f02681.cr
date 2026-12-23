abstract class Foo
  abstract def foo(x : Int32, *y)
end

class Bar < Foo
  def foo(x : Int32, *z); end
  def foo(y : Int32 | String, *z); end
end
