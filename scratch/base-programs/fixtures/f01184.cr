class Foo
  def initialize
    @x = {} of Int32 => String
  end

  def x
    @x
  end
end

Foo.new.x
