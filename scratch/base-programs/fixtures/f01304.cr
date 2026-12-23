class Foo(T)
  def initialize
    @x = nil
  end

  def x
    @x
  end
end

Foo(Int32).new.x
