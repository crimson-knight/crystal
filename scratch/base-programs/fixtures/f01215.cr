class Foo
  def initialize
    @x = instance_sizeof(Foo)
  end

  def x
    @x
  end
end

Foo.new.x
