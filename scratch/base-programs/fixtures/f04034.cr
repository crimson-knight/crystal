class Foo
  @x = 1
end

class Bar < Foo
  @y = 2
end

foo = Bar.new.as(Foo)
sizeof(typeof(foo))
