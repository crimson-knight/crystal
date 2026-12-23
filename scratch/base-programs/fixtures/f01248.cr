class Foo
  def initialize
    @x = 1
  end

  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

Foo.new.x
