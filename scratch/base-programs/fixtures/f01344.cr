class Foo
  def initialize
    @x, @y = Bar.method
  end

  def x
    @x
  end
end

class Bar
  def self.method : {Int32, Bool}
    {1, true}
  end
end

Foo.new.x
