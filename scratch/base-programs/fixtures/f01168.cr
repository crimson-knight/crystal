class Foo(T)
  @x : self | Nil

  def x
    @x
  end
end

Foo(Int32).new.x
