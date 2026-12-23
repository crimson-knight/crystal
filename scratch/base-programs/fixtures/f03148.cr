class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end

  def foo
    yield
    ->{ self }
  end
end

foo = Foo.new(42)
foo2 = foo.foo { }
foo2.call.x
