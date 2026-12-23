class Gen(T)
end

module Foo(T)
  abstract def foo(x : Gen(T))
end

class Bar
  include Foo(Int32)

  def foo(x : Gen(Int32))
  end
end
