class Foo
  @foo : {Foo, Foo}?

  def initialize(@x : Int32)
  end

  def foo=(@foo)
  end

  def x
    @x
  end
end

foo = Foo.new(1)
foo.foo = {Foo.new(2), Foo.new(3)}
foo.x
