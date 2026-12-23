class Foo
  @x : Int64

  def initialize
    @x = 10
  end

  def x
    @x
  end
end

Foo.new.x
