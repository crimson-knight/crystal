class Foo
  @x : Int32?

  def initialize(@x)
  end

  def x
    @x
  end
end

class Bar < Foo
  def initialize
  end
end

Bar.new.x
