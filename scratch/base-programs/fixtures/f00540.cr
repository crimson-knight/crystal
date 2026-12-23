require "prelude"

abstract class Foo
  abstract def foo?
end

abstract class Bar < Foo
end

Pointer(Foo).malloc(1_u64).value.foo?
