class Foo
  def initialize
    @x = 1.responds_to?(:foo)
  end

  def x
    @x
  end
end

Foo.new.x
