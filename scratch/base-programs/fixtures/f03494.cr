class Foo(T)
end

class Bar(T) < Foo(T)
end

def foo(x : Bar)
end

Bar(Int32).new.as(Foo(Int32)).is_a?(Bar) ? 2 : 3
