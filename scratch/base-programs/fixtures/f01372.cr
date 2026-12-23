class Foo(T)
  @x = Bar(Int32).new

  def initialize
  end

  def x
    @x = Bar.new(1)
    @x
  end
end

class Bar(T)
  def initialize
  end

  def initialize(x : T)
  end
end

Foo(Int32).new.x
