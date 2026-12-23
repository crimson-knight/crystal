class Foo
end

class Gen(T)
  def initialize
    @x = begin
      1
      T.new
    end
  end

  def x
    @x
  end
end

Gen(Foo).new.x
