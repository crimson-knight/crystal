struct NamedTuple
  def named_args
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

t = {a: Foo.new(1)}
f = t.named_args[:a].new(2)
f.x
