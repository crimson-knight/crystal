class Foo
  def initialize
    @x = uninitialized Int32
    @x + 1
  end

  def x
    @x
  end
end

Foo.new.x
