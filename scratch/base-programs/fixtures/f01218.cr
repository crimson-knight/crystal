CONST = 1

class Foo
  def initialize
    @x = CONST
  end

  def x
    @x
  end
end

Foo.new.x
