class Parent
  def initialize
    @x = 1
  end
end

class SubParent < Parent
end

class Foo < SubParent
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
