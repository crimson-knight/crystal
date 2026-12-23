class Bar
end

class Foo
  def initialize
    @x = Bar.new
  end

  def x
    @x
  end
end

Foo.new.x
