require "prelude"

abstract class Foo
  abstract def foo?
end

class Bar(T) < Foo
  def foo?
    true
  end
end

Pointer(Foo).malloc(1_u64).value.foo?
