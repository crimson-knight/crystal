class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

def foo(f : Foo)
  Foo.new(f.x)
end

->foo(Foo)
