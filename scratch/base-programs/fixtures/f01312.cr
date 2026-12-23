class Foo(T)
  def initialize
    @x = Pointer(T).malloc(1_u64)
  end

  def x
    @x
  end
end

Foo(Int32).new.x
