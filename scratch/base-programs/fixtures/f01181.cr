class Foo
  def initialize
    @x = [] of Int32
  end

  def x
    @x
  end
end

Foo.new.x
