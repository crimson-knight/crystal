abstract class Foo
  abstract def foo(*, foo : Int32)
end

class Bar < Foo
  def foo(**kargs : String)
  end
end
