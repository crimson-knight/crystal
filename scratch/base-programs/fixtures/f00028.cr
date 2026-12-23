module Moo(T)
end

module Moo2(T)
  include Moo(T)
end

abstract class Foo
  abstract def foo(x : Moo2(Int32))
end

class Bar < Foo
  def foo(x : Moo(Int32))
  end
end
