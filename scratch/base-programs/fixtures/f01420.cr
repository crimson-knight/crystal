class Foo
end

class Gen(T)
  @x = T.new

  def x
    @x
  end
end

Gen(Foo).new.x
