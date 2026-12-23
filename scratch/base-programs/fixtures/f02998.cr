class Foo
  @x : Bool

  def initialize(@x)
  end

  def x
    @x
  end
end

Foo.new(true).x
