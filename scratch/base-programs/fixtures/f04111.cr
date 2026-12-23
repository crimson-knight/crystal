abstract struct Foo
  def initialize
    @x = 21
  end

  def x=(@x)
  end

  def x
    @x
  end
end

struct Bar < Foo
  def initialize
    @x = 42
  end
end

struct Baz < Foo
end

foo = Bar.new.as(Foo)
foo.x = 84
foo.x
