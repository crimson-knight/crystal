class Foo(T)
  macro method_missing(call)
    1
  end
end

Foo(Int32).new.foo
