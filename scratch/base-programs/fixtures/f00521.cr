require "prelude"

abstract class Foo(T)
end

class Bar(T) < Foo(T)
  def foo
  end
end

a = [] of Foo(Int32)
a.each &.foo
1
