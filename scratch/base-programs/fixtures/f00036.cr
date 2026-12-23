abstract class Foo(T)
  abstract def foo(x : T)
end

class Bar(U) < Foo(U)
  def foo(x : U)
  end
end
