class Foo(T)
  @x : T?

  def x
    @x
  end
end

class Bar < Foo(Int32)
end

Bar.new.x
