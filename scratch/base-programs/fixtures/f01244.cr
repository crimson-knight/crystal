class Foo
end

class Gen(T)
  def initialize
    @x = @y = T.new
  end

  def y
    @y
  end
end

Gen(Foo).new.y
