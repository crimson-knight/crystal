class Foo
end

class Bar
end

class Gen(T)
  def initialize
    @x = T.new || Foo.new
  end

  def x
    @x
  end
end

Gen(Bar).new.x
