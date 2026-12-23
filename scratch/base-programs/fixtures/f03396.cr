class Foo(T)
  @x = 42

  def x
    @x
  end
end

class Bar < Foo(Int32)
end

Bar.new.x
