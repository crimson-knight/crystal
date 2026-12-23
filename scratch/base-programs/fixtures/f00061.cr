abstract class Foo
  abstract def foo(*args : Int32)
end

class Bar < Foo
  def foo(*args : String)
  end
end
