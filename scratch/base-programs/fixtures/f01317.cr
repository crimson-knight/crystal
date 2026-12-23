class Foo
  @x = 1

  def initialize(@x)
  end

  def initialize
  end

  def x
    @x
  end
end

Foo.new.x
