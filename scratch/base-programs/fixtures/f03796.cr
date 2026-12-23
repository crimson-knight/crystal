class Foo
  @x : Int32

  def initialize(@x = bar)
  end

  def x
    @x
  end

  def bar
    42
  end
end

Foo.new.x
