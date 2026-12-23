class Foo(T)
  @x : Int32?

  def x
    @x
  end
end

class Bar(T) < Foo(T)
end

class Baz < Bar(Int32)
end

Baz.new.x
