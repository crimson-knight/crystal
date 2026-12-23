class Parent
  def initialize
    @x = 1
  end
end

class Foo < Parent
  def initialize
    super
    @x + 2
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
