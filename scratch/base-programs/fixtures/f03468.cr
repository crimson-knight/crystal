class Foo(T)
end

foo = Foo(Int32 | Float64).new
foo.is_a?(Foo(Int32)) ? 1 : 2
