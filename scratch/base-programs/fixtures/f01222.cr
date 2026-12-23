enum Color
  Red
  Green
  Blue
end

class Foo
  def initialize
    @x = Color::Red
  end

  def x
    @x
  end
end

Foo.new.x
