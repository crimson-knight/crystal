class Foo(T)
  @x = 1 + 2

  def x
    @x
  end
end

Foo(Int32).new.x
