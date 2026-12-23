class Foo(T)
  @x : T = 10

  def x
    @x
  end
end

Foo(Int64).new.x
