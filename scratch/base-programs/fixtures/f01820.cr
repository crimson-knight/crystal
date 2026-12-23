module Foo(T)
  def foo
    T
  end
end

class Gen(U)
  extend Foo(U)
end

Gen(Int32).foo
