class Cxx
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

class Baz(T) < Bar(T)
end

Baz(Cxx).new.is_a?(Foo)
