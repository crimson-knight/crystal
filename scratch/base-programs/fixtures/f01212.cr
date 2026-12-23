class Foo
  def initialize
    @x = 1.is_a?(Char)
  end

  def x
    @x
  end
end

Foo.new.x
