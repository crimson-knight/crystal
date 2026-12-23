class Foo
  def initialize
    @foo = uninitialized NoReturn
    @x = 1
  end

  def x
    @x
  end
end

Foo.new.x
