class Foo
  def initialize
    self
    @x = 1
  end

  def x
    @x
  end
end

Foo.new.x
