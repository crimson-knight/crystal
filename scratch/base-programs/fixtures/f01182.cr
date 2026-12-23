class Foo
  def initialize
    @x = [] of Int32.class
  end

  def x
    @x
  end
end

Foo.new.x
