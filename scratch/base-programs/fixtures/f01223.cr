class Foo
  def initialize
    @x = 1
    @x = 1.5
  end

  def x
    @x
  end
end

Foo.new.x
