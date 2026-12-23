annotation Foo
end

class Base
  @x : Nil
end

class Child < Base
  @[Foo]
  @x : Nil
end
