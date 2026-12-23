abstract class Foo
  abstract def foo(**kargs : String)
end

class Bar < Foo
  def foo(*, foo : Int32 = 0, **kargs)
  end
end
