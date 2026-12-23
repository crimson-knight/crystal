module Foo(T)
  abstract def foo(x : T)
end

class Bar(U)
  include Foo(U)

  def foo(x : U)
  end
end
