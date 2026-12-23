require "prelude"

abstract class Foo(T)
end

a = [] of Foo(Int32)
a.each &.foo
1
