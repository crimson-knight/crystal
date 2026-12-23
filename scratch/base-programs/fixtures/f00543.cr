require "prelude"

abstract class Foo(T)
  abstract def foo?
end

abstract class Bar(T) < Foo(T)
end

Bar(Int32)

Pointer(Foo(Int32)).malloc(1_u64).value.foo?
