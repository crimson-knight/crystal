require "prelude"

class Bar(T)
end

alias Foo = Int32 | Bar(Foo)

a = 1.as(Foo)
b = a.as(Int32)
b
