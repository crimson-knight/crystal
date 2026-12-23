enum Color
  Red
  Green
  Blue
end

class Foo
  @x : Color = :red

  def x
    @x
  end
end

Foo.new.x
