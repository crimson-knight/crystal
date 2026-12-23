class Foo
  def initialize
    @x = {x: 1, y: "foo"}
  end

  def x
    @x
  end
end

Foo.new.x
