struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

def foo
  Foo.new(1)
end

foo.x
