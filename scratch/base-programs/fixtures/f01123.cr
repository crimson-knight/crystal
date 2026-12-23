class Foo
  def initialize
    x = @x
    @x = 1
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
