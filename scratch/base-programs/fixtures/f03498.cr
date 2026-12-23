class Cxx
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

class Baz(T) < Bar(T)
end

Baz(Cxx).new.as(Foo(Cxx)).is_a?(Bar)
