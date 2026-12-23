class Foo
  @x : Int32

  def initialize
    @x = 1
  end

  def x
    @x
  end
end

class Bar < Foo
  def initialize(x)
    super()
  end

  def initialize(x)
    previous_def(x)
  end
end

Bar.new(10).x
