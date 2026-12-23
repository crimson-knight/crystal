class Foo(T)
end

alias Alias = Foo(Int32)

class Foo(T)
  @x = 1

  def x
    @x
  end
end

Foo(Int32).new.x + 1
