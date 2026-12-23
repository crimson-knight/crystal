require "prelude"

abstract class Foo
end

if 1 == 2
  true
else
  Pointer(Foo).malloc(1_u64).value.foo
end
