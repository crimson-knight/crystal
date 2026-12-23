abstract class Foo
  abstract def foo(a : Int32, b : String)
end

class Bar < Foo
  def foo(*args : Int32 | String)
  end
end
