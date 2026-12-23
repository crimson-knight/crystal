class Foo
  @x : Int32

  def initialize
    x = 1
    @x = x
  end

  def x
    @x
  end
end

class Bar < Foo
  @x : String
end

Bar.new.x
