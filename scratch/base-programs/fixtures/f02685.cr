abstract class Foo
  abstract def foo(x : Int32, *, y)
end

class Bar < Foo
  def foo(x : Int32, **opts); end
  def foo(z : Int32, *, y); end
end
