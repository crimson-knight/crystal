module Base(T)
end

abstract struct Foo
  include Base(Foo)
end

struct Bar < Foo
end
