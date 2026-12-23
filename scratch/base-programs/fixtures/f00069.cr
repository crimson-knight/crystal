abstract class Foo
  abstract def foo(**kargs : Int32)
end

class Bar < Foo
  def foo(**kargs : String)
  end
end
