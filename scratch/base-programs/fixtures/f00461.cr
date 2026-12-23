class Gen(T)
  def foo
    sizeof(T)
  end
end

class Foo(I)
  def initialize(@x : Gen(I))
  end
end

Foo.new(Gen(Int32).new)

x = 1.as?(Gen)
x.foo if x
