class Foo
end

class Gen(T)
  def initialize
    @x = @y = T.new
  end

  def x
    @x
  end
end

Gen(Foo).new.x
