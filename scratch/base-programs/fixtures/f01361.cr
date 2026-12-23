class Foo
  def initialize
    @x = self
  end

  def x
    @x
  end
end

Foo.new.x
