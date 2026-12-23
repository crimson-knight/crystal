class Foo
  def initialize
    @x = sizeof(Int32)
  end

  def x
    @x
  end
end

Foo.new.x
