class Foo
  @x = 1
end

class Bar < Foo
  @y = 2
end

class Baz < Bar
  @z = 2
end

bar = Baz.new.as(Bar)
instance_sizeof(typeof(bar))
