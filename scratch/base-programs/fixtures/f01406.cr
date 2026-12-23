class Foo
  @x = 0

  def initialize
    @x = 1 if 1 == 2
  end

  def x
    @x
  end
end

Foo.new.x
