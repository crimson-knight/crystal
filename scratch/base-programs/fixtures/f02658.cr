class Foo
  @[Deprecated("Do not use me")]
  macro m
  end

  macro b
    Foo.m
  end
end

Foo.b
Foo.b
