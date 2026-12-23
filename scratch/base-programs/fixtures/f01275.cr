class Foo
  @x : Int32
  @x = 1

  def x
    @x
  end
end

class Bar < Foo
  def initialize
  end
end

Bar.new.x
