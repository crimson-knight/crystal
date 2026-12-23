class Foo(T)
  @x = 1

  def x
    @x
  end
end

alias Rec = Foo(Rec)

Foo(Rec).new.x + 1
