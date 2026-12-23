class Foo(N)
  def initialize
    @x = uninitialized Char[N]
  end

  def x
    @x
  end
end

Foo(1).new.x
