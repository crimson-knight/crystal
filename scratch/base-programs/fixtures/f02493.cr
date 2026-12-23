class Foo(T)
  @x = uninitialized T

  def x
    @x
  end
end

Foo(Int32).new.x
