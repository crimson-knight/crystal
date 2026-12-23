class Foo(T)
end

class Bar < Foo(Int32)
end

bar = Bar.new
bar.is_a?(Foo(Float32))
