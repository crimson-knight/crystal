class Foo
  def initialize(@x : Int32)
    @y = nil
  end

  def initialize
    initialize(1)
    @y = 2
  end

  def y
    @y
  end
end

Foo.new.y
