require "prelude"

abstract class Foo(T)
  abstract def foo?
end

Pointer(Foo(Int32)).malloc(1_u64).value.foo?
