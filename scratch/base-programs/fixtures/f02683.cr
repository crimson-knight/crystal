abstract class Foo
  abstract def foo(x : Int32 | String)
end

class Bar < Foo
  def foo(x : Int32); end
  def foo(x : String); end
  def foo(y : Int32 | String); end
end
