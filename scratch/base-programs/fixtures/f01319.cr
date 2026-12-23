class Bar(T)
end

alias Rec = Int32 | Nil | Bar(Rec)

class Foo
  @x : Rec

  def x
    @x
  end
end

Foo.new.x
