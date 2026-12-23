class Foo(T)
  @[Deprecated("Do not use me")]
  macro m
  end
end

Foo.m
