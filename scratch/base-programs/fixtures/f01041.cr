class Foo(T)
end

class Bar(T) < Foo(T)
end

Foo(Int32) || Bar(Int32)
