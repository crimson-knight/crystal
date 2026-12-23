struct Tuple
  def type_args
    T
  end
end

class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

t = {Foo.new(1)}
f = t.type_args[0].new(2)
f.x
