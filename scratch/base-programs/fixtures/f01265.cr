class Foo
  @x : Int32

  def initialize
    @x = 1
  end
end

class Bar < Foo
  def initialize
    @y = 2
  end
end
