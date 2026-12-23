class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

f = Foo.new(1)
p = f.as(Void*)
f = p.as(Foo)
f.x
