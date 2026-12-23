require "prelude"

abstract class Foo
end

a = [] of Foo
a.each &.foo
1
