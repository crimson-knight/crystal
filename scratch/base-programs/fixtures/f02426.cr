module Base(T)
end

abstract struct Foo
  include Base(Foo)
end
