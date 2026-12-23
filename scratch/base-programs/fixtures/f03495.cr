class Cxx
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

class Baz < Bar(Cxx)
end

Baz.new.is_a?(Foo)
