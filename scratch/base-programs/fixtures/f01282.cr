class Foo
  def initialize
    self.class
    @x = 1
  end

  def x
    @x
  end
end

Foo.new.x
