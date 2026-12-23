class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Bar < Foo
  @x : Int32
end
