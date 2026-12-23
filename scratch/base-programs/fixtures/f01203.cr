class Foo
  def initialize
    @x = 1 == 1 ? 1 : true
  end

  def x
    @x
  end
end

Foo.new.x
