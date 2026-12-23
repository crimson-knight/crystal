class Foo
  @x : Foo.class

  def initialize(@x : Class)
  end

  def x
    @x
  end
end

Foo.new(Foo).x
