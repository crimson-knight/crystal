module Foo(T)
  def foo
    T
  end
end

module Gen(U)
  extend Foo(U)
end

Gen(Int32).foo
