class Foo
  def initialize(@x)
  end

  def x
    @x
  end
end

class Bar < Foo
  def initialize(@x : Int32)
  end
end

foo = Bar.new(42)
foo.x
