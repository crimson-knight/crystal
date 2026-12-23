module Base(T, N)
end

abstract struct Foo
  include Base(Foo, 10)
end
