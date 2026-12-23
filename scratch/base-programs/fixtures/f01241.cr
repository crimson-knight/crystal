class Foo
end

class Bar
end

class Gen(T)
  def initialize
    @x = 1 == 2 ? T.new : Foo.new
  end

  def x
    @x
  end
end

Gen(Bar).new.x
