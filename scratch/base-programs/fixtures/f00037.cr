module Foo(T)
  abstract def foo(x : T)
end

class Bar
  include Foo(Int32)

  def foo(x : Int32)
  end
end
