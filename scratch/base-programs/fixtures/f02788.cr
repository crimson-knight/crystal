enum Color
  Red
  Green
  Blue
end

class Foo
  @x : Color = :blue

  def x
    @x
  end
end

Foo.new.x
