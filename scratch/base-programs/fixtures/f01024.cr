class Foo(T)
  @x : Int32?

  def x
    @x
  end
end

class Bar < Foo(Int32)
end

Bar.new.x
