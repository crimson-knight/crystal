class Foo
  def initialize
    @x = self
  end

  def x
    @x
  end
end

class Bar < Foo
end

Foo.new.x
