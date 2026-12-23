class Foo
  @x : Int32?

  def initialize
    @x = 1
  end

  def initialize(x)
  end

  def x
    @x
  end
end

Foo.new.x
