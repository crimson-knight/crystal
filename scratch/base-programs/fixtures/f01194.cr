class Foo
  def initialize
    @x = (1 + 2).as?(Int32)
  end

  def x
    @x
  end
end

Foo.new.x
