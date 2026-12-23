struct Nil
  def to_i!
    0
  end
end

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
    @x = nil
  end
end

bar = Bar.new
bar.x.to_i!
