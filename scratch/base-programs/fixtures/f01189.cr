class Foo
  def initialize
    @x = {1, "foo"}
  end

  def x
    @x
  end
end

Foo.new.x
