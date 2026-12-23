enum E
  One
  Two
  Three
end

class Foo
  @x : E

  def initialize
    @x = :two
  end

  def x
    @x
  end
end

Foo.new.x
