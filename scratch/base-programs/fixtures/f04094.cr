struct Foo(T)
  def initialize(@x : T)
  end

  def x
    @x
  end

  def x=(@x)
  end
end

def foo(f)
  f.x = 2
end

f = Foo(Int32).new(1)

foo(f)

f.x
