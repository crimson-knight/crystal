class Foo
  def initialize(@x : Int32)
  end

  def initialize
    initialize(1)
  end

  def x
    @x
  end
end

Foo.new.x
