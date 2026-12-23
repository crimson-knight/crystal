abstract struct Foo
end

struct Bar < Foo
  def initialize
    @x = 1
  end

  def x
    @x
  end
end

struct Baz < Foo
  def initialize
    @x = 2
  end

  def x
    @x
  end
end

foo = Bar.new || Baz.new
foo.x
