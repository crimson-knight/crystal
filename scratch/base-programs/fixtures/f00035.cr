abstract class Foo(T)
  abstract def foo(x : T)
end

abstract class Bar(U) < Foo(U)
end

class Baz < Bar(Int32)
  def foo(x : Int32)
  end
end
