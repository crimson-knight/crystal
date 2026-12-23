class Foo
  @x = 0
end

class Bar(T) < Foo
  @x = 0
end

class Baz < Bar(Int32)
  @valid = true
end

Baz.new
