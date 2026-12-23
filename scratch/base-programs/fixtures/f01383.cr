class Foo
  @x = 0

  def x
    @x
  end
end

class Bar < Foo
  def initialize
    @x = 1
    @z = 1
  end
end

Bar.new.x
