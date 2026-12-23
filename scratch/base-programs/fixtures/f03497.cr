class Cxx
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

class Baz < Bar(Cxx)
end

Baz.new.as(Foo(Cxx)).is_a?(Bar)
