class Foo(T)
  @x = 1

  def x
    @x
  end
end

class Bar(T) < Foo(T)
  @y = 2
end

Bar(Char).new.x
